import CoreGraphics
import Darwin
import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `FileSystemActions+Looking.swift` | What a read shows of a file made to be looked at: a movie's frames, a document's pages, a page's screens, a 3D model's sides, on one sheet or one of them by itself, and a part of any picture, as large as the model takes in; only of the file that was let in, and never of a page whose text had a secret taken out |

extension FileSystemActions {
    struct Look: Sendable {
        let at: Double?
        let area: CGRect
        var interval: Range<Double>? = nil

        static func asked(_ input: [String: JSONValue]) -> Result<Look?, FileReadFailure> {
            let at = input["at"].flatMap { $0 == .null ? nil : $0 }, crop = input["crop"].flatMap { $0 == .null ? nil : $0 }
            if let range = input["interval"], range != .null {
                guard at == nil, crop == nil, let pair = range.arrayValue, pair.count == 2,
                      let start = pair[0].doubleValue, let end = pair[1].doubleValue, start >= 0, start < end, end.isFinite else {
                    return .failure(FileReadFailure(message: "Use interval:[start,end] in seconds, without at or crop.", code: "bad_input"))
                }
                return .success(Look(at: nil, area: Sight.whole, interval: start..<end))
            }
            guard at != nil || crop != nil else { return .success(nil) }
            let moment = at.flatMap(\.doubleValue)
            guard at == nil || moment != nil else {
                return .failure(FileReadFailure(message: "at is one number: a movie's second, a page or screen from 1, or a 3D model's turn in degrees.", code: "bad_input"))
            }
            guard let crop else { return .success(Look(at: moment, area: Sight.whole)) }
            let parts = crop.arrayValue?.compactMap(\.doubleValue) ?? []
            let whole = parts.count == 4 && parts.allSatisfy { (0...1).contains($0) } && parts[0] + parts[2] <= 1.001 && parts[1] + parts[3] <= 1.001
            let area = whole ? CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]).intersection(Sight.whole) : .null
            guard !area.isEmpty else {
                return .failure(FileReadFailure(message: "crop is [x, y, width, height] as parts of the whole picture from its top left, each from 0 to 1, and it must hold some of it.", code: "bad_input"))
            }
            return .success(Look(at: moment, area: area))
        }
    }

    package final class PictureRead: TurnPart, Sendable {
        package static let unset: PictureRead? = nil
        package let act: String
        private let held = Mutex<String?>(nil)
        package var version: String? { held.withLock { $0 } }

        static func remember(_ version: String, in turn: Turn?) {
            guard let turn, let read = turn[PictureRead.self], read.act == turn.act else { return }
            read.held.withLock { $0 = version }
        }

        package init(act: String) { self.act = act }
    }

    struct Admitted: Sendable {
        let url: URL
        let handle: FileHandle
        let bytes: Int64
        let version: String

        init?(_ url: URL, _ handle: FileHandle) {
            var info = stat()
            guard unsafe fstat(handle.fileDescriptor, &info) == 0 else { return nil }
            bytes = info.st_size
            (self.url, self.handle, version) = (url, handle, FileSystemActions.fileVersion(url, info))
        }

        var stands: Bool { (try? FileSystemActions.currentVersion(url)) == version }
    }

    package static func currentVersion(_ path: URL) throws -> String? {
        guard let info = try VerifiedPath.entryMetadata(path) else { return nil }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw FileReadFailure(message: "I couldn’t confirm a regular file here.", code: "unsupported_file_type")
        }
        return fileVersion(path, info)
    }

    static func seen(_ file: URL, _ look: Look?, hiding: Set<Int> = [], sink: LocalToolImage.Sink, sheetImage: String? = nil,
                     by draw: (Double?, CGRect, Int) async throws -> Sight) async throws -> [String: JSONValue] {
        let sight: Sight
        do { sight = try await draw(look?.at, look?.area ?? Sight.whole, sink.limit.side) }
        catch is CancellationError { throw CancellationError() }
        catch let refusal as PartCallError { return ["look_error": .string(refusal.code), "look": .string(refusal.message)] }
        catch { return ["look_error": .string("undrawn"), "look": .string("This file could not be drawn: " + error.localizedDescription)] }
        guard let picture = LocalToolImage.picture(sight.image, points: .infinity, within: sink.limit) else {
            return ["look_error": .string("undrawn"), "look": .string(Sight.undrawn.message)]
        }
        let shown = LocalToolImage.deliver(picture, name: sheetImage.map { Original.prefix + $0 } ?? file.lastPathComponent,
                                           id: sheetImage ?? Turn.mintID(), sink: sink)
        guard var fields = shown.objectValue, fields["status"] == .string("ok") else {
            return ["look_error": .string("not_shown"), "look": .string(shown.objectValue?["error"]?.stringValue ?? LocalToolImage.roundFull)]
        }
        fields["status"] = nil
        fields["kind"] = .string(sight.shape.kind.rawValue)
        fields["whole_width"] = .double(sight.shape.width.rounded())
        fields["whole_height"] = .double(sight.shape.height.rounded())
        fields["seconds"] = sight.shape.seconds.map(JSONValue.double)
        if sight.moments.first?.asked != nil {
            fields["shows"] = .array(sight.moments.map { moment in
                var key: [String: JSONValue] = ["at": .double(moment.at)]
                key["asked"] = moment.asked.map(JSONValue.double)
                if file.pathExtension.lowercased() == Reel.type { key["name"] = .string(moment.name) }
                return .object(key)
            })
            let frames = sight.shape.kind == .picture ? "\(sight.count) frames. " : ""
            fields["look"] = .string(frames + (look?.at == nil ? "Seconds. at opens one, interval samples a range." : "Seconds."))
        } else if sight.moments.count > 1 {
            fields["shows"] = .array(sight.moments.map { .object(["at": .double($0.at), "name": .string($0.name)]) })
            fields["look"] = .string("\(sight.moments.count) of \(sight.count). Pass at for one, crop for a part.")
        } else if sight.count > 1 { fields["shows"] = .string(sight.moments[0].name) }
        if look?.at == nil, !hiding.isEmpty {
            fields["not_shown"] = .string("Page \(hiding.sorted().map(String.init).joined(separator: ", ")): something secret was taken out of the text, so the picture is not shown.")
        }
        if let area = look?.area, area != Sight.whole { fields["crop"] = .array([area.minX, area.minY, area.width, area.height].map { .double(Double($0)) }) }
        return fields
    }
}
