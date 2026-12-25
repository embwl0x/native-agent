import CoreGraphics
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileSystemActions+Sheet.swift` | One named picture sheet per page. Each numbered place keeps the revision of its verified original or the reason it could not be seen |

extension FileSystemActions {
    package struct Original: Sendable {
        package static let prefix = "sheet://"
        package let path: String
        let version: String

        package func bytes(at file: URL) throws -> Data {
            guard file.path == path else { throw changed }
            do { return try FileSystemActions.pictureBytes(file, handle: FileSystemActions.openRegularReadHandle(file), version: version).data }
            catch let failure as FileReadFailure where failure.code == "file_changed" { throw changed }
        }

        private var changed: PartCallError {
            PartCallError(code: "file_changed", message: "The picture changed since the sheet was drawn. Read it again.")
        }
    }

    static func pictureBytes(_ file: URL, handle: FileHandle, version: String = "") throws -> (data: Data, version: String) {
        guard let admitted = Admitted(file, handle) else { throw FileReadFailure(message: "Cannot inspect picture.", code: "read_failed") }
        let bytes = try readFileWindow(handle: handle, path: file, maxBytes: LocalToolImage.sourceMaximumBytes,
                                       offset: 0, expectedVersion: version, preserveInvalidUTF8: true)
        guard admitted.stands else { throw FileReadFailure(message: "The picture changed during the read.", code: "file_changed") }
        guard bytes.totalBytes > 0, bytes.totalBytes <= LocalToolImage.sourceMaximumBytes else {
            throw FileReadFailure(message: "I need a nonempty picture of at most \(LocalToolImage.sourceMaximumBytes / 1_048_576) MiB.", code: "bad_image_size")
        }
        guard bytes.totalBytes == bytes.data.count else { throw FileReadFailure(message: "Incomplete picture.", code: "read_failed") }
        return (bytes.data, bytes.version)
    }

    @concurrent package static func pictureSheet(_ input: [String: JSONValue], original: Original?, sink: LocalToolImage.Sink?, preview: Bool, session: String?,
        resolve: @Sendable (String) async throws -> URL) async throws -> (JSONValue, [String: Original]) {
        if !preview {
            guard let sink, sink.takesImages else {
                return (errResult("I need vision for a sheet. Read paths separately for OCR.", code: "no_vision"), [:])
            }
            guard sink.round.hasRoom else { return (LocalToolImage.deferred(input, path: input["path"]?.stringValue ?? ""), [:]) }
        }
        let paths: [String], matched: Int, next: JSONValue?
        if let original {
            (paths, matched, next) = ([original.path], 1, nil)
        } else if let list = input["paths"]?.arrayValue {
            paths = list.prefix(Sight.onSheet).compactMap(\.stringValue)
            matched = list.count
            next = list.count > paths.count ? .object(["paths": .array(Array(list.dropFirst(paths.count)))]) : nil
        } else {
            let folder = try await resolve(input["path"]?.stringValue ?? "")
            do { (paths, matched, next) = try picturePage(folder, input: input, session: session, preview: preview) }
            catch { return (errResult(error.message, code: error.code), [:]) }
        }
        guard !paths.isEmpty else { return (errResult("No pictures matched.", code: "no_match"), [:]) }
        guard let sink, !preview else {
            for path in paths {
                let file = try await resolve(path)
                guard try readPathIsDirectory(file) == false else { return (errResult("I need a file at \(path).", code: "bad_input"), [:]) }
            }
            return (.object(["ok": .bool(true)]), [:])
        }
        if let original {
            let file = try await resolve(original.path)
            do {
                let look = try Look.asked(input).get()
                let data = try original.bytes(at: file)
                var fields = try await seen(file, look, sink: sink) {
                    try await Sight.look(image: data, at: $0, area: $1, side: $2, interval: look?.interval, maximumPixels: LocalToolImage.sourceMaximumPixels)
                }
                if let code = fields["look_error"]?.stringValue {
                    return (errResult(fields["look"]?.stringValue ?? code, code: code, path: file), [:])
                }
                fields["path"] = input["path"]
                fields["file"] = .string(file.path)
                fields["status"] = .string("ok")
                fields["note"] = .string("Use this same path argument in reply.attach for the original.")
                return (.object(fields), [:])
            } catch let failure as PartCallError { return (errResult(failure.message, code: failure.code, path: file), [:]) }
            catch let failure as FileReadFailure { return (errResult(failure.message, code: failure.code, path: file), [:]) }
        }
        let sheet = try Sight.Sheet(comparing: paths.count, within: sink.limit)
        let imageID = Turn.mintID(), id = Original.prefix + imageID
        var originals: [String: Original] = [:], rows: [JSONValue] = [], labels: [String] = [], pictures: [CGImage?] = []
        for (index, path) in paths.enumerated() {
            try Task.checkCancellation()
            let number = String(index + 1)
            let filename = TurnSecretRedactor.redactText((path as NSString).lastPathComponent)
                .components(separatedBy: .controlCharacters).joined(separator: " ")
            var fields: [String: JSONValue] = ["path": .string(path)]
            do {
                let file = try await resolve(path)
                guard VerifiedImageRead.isImagePath(file) else { throw PartCallError(code: "not_image", message: "Unsupported picture type.") }
                let bytes = try pictureBytes(file, handle: openRegularReadHandle(file))
                fields["path"] = .string(file.path)
                fields["bytes"] = .int(Int64(bytes.data.count))
                fields["revision"] = .string(String(bytes.version.prefix(16)))
                guard let drawn = LocalToolImage.thumbnail(bytes.data, within: sink.limit, side: Double(sheet.cellSide)) else {
                    throw PartCallError(code: "bad_picture", message: "Unreadable or over \(LocalToolImage.sourceMaximumPixels / 1_000_000) megapixels.")
                }
                fields["source_width"] = .int(Int64(drawn.sourceWidth))
                fields["source_height"] = .int(Int64(drawn.sourceHeight))
                fields["image_pixels"] = .bool(true)
                var label = number
                if let sequence = drawn.sequence {
                    fields["shows"] = .string("\(sequence.unit) 1 of \(sequence.count)")
                    label += " · 1/\(sequence.count)"
                }
                originals[id + "/" + number] = Original(path: file.path, version: bytes.version)
                pictures.append(drawn.pixels)
                labels.append(label + "  " + filename)
            } catch is CancellationError { throw CancellationError() }
            catch {
                fields["ok"] = .bool(false)
                fields["error"] = .string(error.localizedDescription)
                pictures.append(nil)
                labels.append(number + " ×")
            }
            rows.append(.object(["name": .string(number), "result": .object(fields)]))
        }
        var fields: [String: JSONValue] = ["files": .array(rows), "matched": .int(Int64(matched)), "read_mode": .string("sheet")]
        if let next {
            fields["has_more"] = .bool(true)
            fields["next"] = next
        }
        guard !originals.isEmpty else {
            fields["ok"] = .bool(false)
            fields["error"] = .string("I couldn't draw any of these pictures.")
            return (.object(fields), [:])
        }
        try Task.checkCancellation()
        let image = try sheet.draw(pictures, labels: labels)
        guard let picture = LocalToolImage.picture(image, points: .infinity, within: sink.limit) else { throw Sight.undrawn }
        let result = LocalToolImage.deliver(picture, name: id, id: imageID, sink: sink)
        guard result.objectValue?["image_pixels"] == .bool(true) else { return (result, [:]) }
        fields["ok"] = .bool(true)
        fields["status"] = .string("ok")
        fields["image_pixels"] = .bool(true)
        fields["width"] = .int(Int64(picture.width))
        fields["height"] = .int(Int64(picture.height))
        fields["name"] = .string(imageID)
        fields["note"] = .string("This turn, files.read or reply.attach path:\"\(id)/N\" for original N. In reply.attach replace N with all for readable originals, or use image:<name> for the sheet.")
        return (.object(fields), originals)
    }
}
