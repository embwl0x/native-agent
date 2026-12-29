import CoreGraphics
import Darwin
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileSystemActions+Sheet.swift` | One named picture sheet per page. Each numbered place keeps the revision of its verified original or the reason it could not be seen |

extension FileSystemActions {
    package struct Original: Codable, Sendable {
        package static let prefix = "sheet://"
        package static func sheetID(_ path: String) -> String? {
            guard path.contains("/sheet-") else { return nil }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            guard name.hasPrefix("sheet-"), UUID(uuidString: String(name.dropFirst(6))) != nil else { return nil }
            return String(name.dropFirst(6))
        }

        package let path: String
        let version: String

        package func bytes(at file: URL) throws -> Data {
            guard file.path.utf8.elementsEqual(path.utf8), !version.isEmpty else { throw changed }
            do { return try FileSystemActions.pictureBytes(file, handle: FileSystemActions.openRegularReadHandle(file), version: version).data }
            catch let failure as FileReadFailure where failure.code == "file_changed" { throw changed }
        }

        package var stands: Bool {
            (try? FileSystemActions.currentVersion(URL(fileURLWithPath: path))) == version
        }

        package func attachment(at file: URL) throws -> Data {
            let data = try bytes(at: file)
            guard LocalToolImage.thumbnail(data, side: 64) != nil else {
                throw PartCallError(code: "bad_picture", message: "I couldn’t read this picture.")
            }
            return data
        }

        private var changed: PartCallError {
            PartCallError(code: "file_changed", message: "The picture changed since the sheet was drawn. Read it again.")
        }
    }

    package static func crop(_ input: [String: JSONValue]) throws -> CGRect {
        try Look.asked(input).get()?.area ?? Sight.whole
    }

    static func pictureBytes(_ file: URL, handle: FileHandle, version: String = "") throws -> (data: Data, version: String) {
        let bytes = try readFileWindow(handle: handle, path: file, maxBytes: LocalToolImage.sourceMaximumBytes,
                                       offset: 0, expectedVersion: version, preserveInvalidUTF8: true)
        guard (try? currentVersion(file)) == bytes.version else { throw FileReadFailure(message: "The picture changed during the read.", code: "file_changed") }
        guard bytes.totalBytes > 0, bytes.totalBytes <= LocalToolImage.sourceMaximumBytes else {
            throw FileReadFailure(message: "I need a nonempty picture of at most \(LocalToolImage.sourceMaximumBytes / 1_048_576) MiB.", code: "bad_image_size")
        }
        guard bytes.totalBytes == bytes.data.count else { throw FileReadFailure(message: "Incomplete picture.", code: "read_failed") }
        return (bytes.data, bytes.version)
    }

    @concurrent package static func pictureSheet(_ input: [String: JSONValue], held: PictureSheet?, turn: Turn, surface: String,
        original: Original?, mapped: (path: String, crop: CGRect)?, sink: LocalToolImage.Sink?, preview: Bool,
        resolve: @Sendable (String) async throws -> URL) async throws -> (JSONValue, PictureSheet?) {
        if !preview {
            guard let sink, sink.takesImages else {
                return (errResult("I need vision for a sheet. Read paths separately for OCR.", code: "no_vision"), nil)
            }
            guard sink.round.hasRoom else { return (LocalToolImage.deferred(input, path: input["path"]?.stringValue ?? ""), nil) }
        }
        let path = input["path"]?.stringValue ?? ""
        if let original, preview {
            _ = try await resolve(original.path)
            return (.object(["ok": .bool(true)]), nil)
        }
        if let original, let sink {
            let file = try await resolve(original.path)
            do {
                let asked = try Look.asked(input).get()
                let look = mapped.map { Look(at: asked?.at, area: $0.crop) } ?? asked
                let data = try original.bytes(at: file)
                var fields = try await seen(file, look, sink: sink, sheetImage: Turn.mintID()) {
                    try await Sight.look(image: data, at: $0, area: $1, side: $2, interval: look?.interval, maximumPixels: LocalToolImage.sourceMaximumPixels, firstIfCropped: true)
                }
                if let code = fields["look_error"]?.stringValue {
                    return (errResult(fields["look"]?.stringValue ?? code, code: code, path: file), nil)
                }
                fields["path"] = mapped.map { JSONValue.string($0.path) } ?? input["path"]
                fields["file"] = .string(file.path)
                fields["read_mode"] = .string("sheet_original")
                fields["status"] = .string("ok")
                fields["note"] = .string("Use this same path argument in reply.attach for the original.")
                return (.object(fields), nil)
            } catch let failure as PartCallError { return (errResult(failure.message, code: failure.code, path: file), nil) }
            catch let failure as FileReadFailure { return (errResult(failure.message, code: failure.code, path: file), nil) }
        }
        let members: [PictureSheet.Member], start: Int, source: String, days: [String: Int], listing: String?
        if let held {
            guard (input["at"] ?? input["interval"] ?? input["crop"]) == nil else {
                return (errResult("Choose one picture by number for a closer look.", code: "bad_input"), nil)
            }
            start = path == held.address ? 0 : held.end
            members = held.members
            source = held.source
            listing = held.listing
            days = held.days
        } else {
            let paths: [String]
            if let list = input["paths"]?.arrayValue {
                paths = list.compactMap(\.stringValue)
            } else {
                guard input["after"] == nil else {
                    return (errResult("Start a fresh sheet without after.", code: "continuation_unavailable"), nil)
                }
                let folder = try await resolve(path)
                if (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == false {
                    return (errResult("This is one file, and sheet compares a folder's pictures. For frames of a film, leave sheet out and give interval.",
                                      code: "not_a_folder", path: folder), nil)
                }
                do {
                    let inventory = try folderInventory(folder, pattern: input["match"]?.stringValue ?? "*", picturesOnly: input["match"] == nil)
                    paths = inventory.names.map { folder.appendingPathComponent($0, isDirectory: false).path }
                } catch { return (errResult(error.message, code: error.code), nil) }
            }
            members = try await PictureSheet.hold(paths, resolve: resolve)
            start = 0
            days = PictureSheet.days(of: members)
            if input["paths"] != nil {
                listing = turn[Listings.self]?.listing(of: members, turn: turn, surface: surface)
                source = "list"
            } else {
                listing = nil
                source = input["match"] == nil ? "the folder" : "matches"
            }
        }
        guard members.indices.contains(start) else { return (errResult("No pictures matched.", code: "no_match"), nil) }
        guard let sink, !preview else {
            guard members[start...].contains(where: { $0.original != nil }) else {
                return (errResult(members[start].failure ?? "No readable picture.", code: "read_failed"), nil)
            }
            return (.object(["ok": .bool(true)]), nil)
        }
        let page = members[start...].prefix(Sight.Sheet.capacity(within: sink.limit))
        let sheet = try Sight.Sheet(comparing: page.count, within: sink.limit)
        let imageID = Turn.mintID(), id = Original.prefix + imageID
        var rows: [JSONValue] = [], labels: [String] = [], pictures: [CGImage?] = []
        for (index, member) in page.enumerated() {
            let path = member.path
            try Task.checkCancellation()
            let number = String(index + 1)
            let filename = TurnSecretRedactor.redactText((path as NSString).lastPathComponent)
                .components(separatedBy: .controlCharacters).joined(separator: " ")
            var fields: [String: JSONValue] = ["path": .string(path)]
            do {
                guard let original = member.original else {
                    throw FileReadFailure(message: member.failure ?? "Unavailable.", code: "read_failed")
                }
                let file = try await resolve(path)
                let data = try original.bytes(at: file)
                fields["bytes"] = .int(Int64(data.count))
                fields["revision"] = .string(String(original.version.prefix(16)))
                guard let drawn = LocalToolImage.thumbnail(data, within: sink.limit, side: Double(sheet.cellSide)) else {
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
        var fields: [String: JSONValue] = ["files": .array(rows), "matched": .int(Int64(members.count)), "read_mode": .string("sheet")]
        let map: PictureSheet.Map?
        if pictures.contains(where: { $0 != nil }) {
            try Task.checkCancellation()
            let layout = try sheet.layout(pictures, labels: labels)
            guard let picture = LocalToolImage.picture(layout.image, points: .infinity, within: sink.limit) else { throw Sight.undrawn }
            let result = LocalToolImage.deliver(picture, name: id, id: imageID, sink: sink)
            guard result.objectValue?["image_pixels"] == .bool(true) else { return (result, nil) }
            let cells = layout.areas.enumerated().compactMap { index, area -> PictureSheet.Map.Cell? in
                guard let area, let original = members[start + index].original else { return nil }
                return .init(number: index + 1, original: original, area: area)
            }
            map = .init(digest: SHA256Hex.of(picture.data), cells: cells)
            fields["ok"] = .bool(true)
            fields["status"] = .string("ok")
            fields["image_pixels"] = .bool(true)
            fields["width"] = .int(Int64(picture.width))
            fields["height"] = .int(Int64(picture.height))
            fields["name"] = .string(imageID)
        } else {
            map = nil
            fields["ok"] = .bool(false)
            fields["error"] = .string("I couldn't draw any of these pictures.")
        }
        let view = PictureSheet(address: id, members: members, source: source, listing: listing, days: days, end: start + page.count, map: map)
        view.describe(start, in: &fields)
        return (.object(fields), view)
    }
}
