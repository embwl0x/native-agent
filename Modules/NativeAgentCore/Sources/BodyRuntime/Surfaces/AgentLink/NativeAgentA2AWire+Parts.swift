import Foundation
import Darwin
import ProviderRouting
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeAgentA2AWire+Parts.swift` | A2A content validation, and an answer's parts in the order it has them: a shown file stands after its paragraph whatever structured copy goes with the answer, a file stays a file, and the text parts joined by a newline are the answer's exact words; file byte ceiling comes from Shared's `ChatAttachmentTypeResolver` |

public struct AgentContactFailure: LocalizedError, Sendable {
    let code: Int
    public let message: String
    public var errorDescription: String? { message }
    static let missing = Self(code: -32001, message: "Task not found")
    var isMissing: Bool { code == Self.missing.code }
}

public enum AgentContactPart: Codable, Sendable, Equatable {
    case text(String)
    case file(name: String, mediaType: String, bytes: Data, metadata: JSONValue)
    case data(JSONValue, metadata: JSONValue)

    static let maximumFileBytes = ChatAttachmentTypeResolver.fileByteLimit
    static let maximumOutputBytes = AgentPeerHTTP.maximumOutputBytes
    static let inputModes = ["text/plain", "application/json", "image/png", "image/jpeg", "image/heic",
        "image/webp", "image/gif", "application/pdf"]

    var isAttachment: Bool { if case .text = self { return false }; return true }

    func accepted(in modes: [String]) -> AgentContactPart? {
        if modes.contains("*/*") { return self }
        switch self {
        case .text: return self
        case .data: return modes.contains("application/json") ? self : nil
        case .file(_, let mediaType, _, _):
            return modes.contains(mediaType) || modes.contains(mediaType.components(separatedBy: "/")[0] + "/*") ? self : nil
        }
    }

    static func decode(_ object: [String: Any], version: String) throws -> Self {
        if version == "0.3", let kind = object["kind"] as? String, !["text", "file", "data"].contains(kind) {
            throw AgentContactFailure(code: -32005, message: "This kind of content is not supported")
        }
        let value = JSONValue(fromFoundation: object)
        guard case .object(let part) = try AgentA2AWire.canonicalPart(value, version: version) else { throw invalidPart }
        let metadata: JSONValue
        if let value = part["metadata"] {
            guard case .object = value else { throw AgentContactFailure(code: -32602, message: "Invalid part details") }
            metadata = value
        } else { metadata = .object([:]) }
        if case .string(let text)? = part["text"] {
            return .text(text)
        } else if let data = part["data"] {
            let bytes = try JSONSerialization.data(withJSONObject: data.foundationObject, options: [.sortedKeys, .fragmentsAllowed])
            guard bytes.count <= 64000 else { throw AgentContactFailure(code: -32602, message: "Data is too large") }
            return .data(data, metadata: metadata)
        } else {
            if let uri = part["url"] {
                guard part["raw"] == nil, case .string(let uri) = uri, uri.utf8.count <= 2048,
                      let url = URL(string: uri), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.host != nil, url.user == nil, url.password == nil, url.fragment == nil else { throw invalidPart }
                throw AgentContactFailure(code: -32005, message: "Send the file's bytes instead of a link")
            }
            guard case .string(let encoded)? = part["raw"], encoded.utf8.count <= NativeAgentA2AWire.maximumEncodedFileBytes,
                  let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count <= maximumFileBytes else { throw invalidPart }
            let mediaType: String
            if case .string(let value)? = part["mediaType"] { mediaType = value } else { mediaType = "application/octet-stream" }
            guard inputModes.contains(mediaType), mediaType != "application/json" else {
                throw AgentContactFailure(code: -32005, message: "This file type cannot be attached")
            }
            let fallback = ["image/png": "attachment.png", "image/jpeg": "attachment.jpg", "image/heic": "attachment.heic",
                "image/webp": "attachment.webp", "image/gif": "attachment.gif", "application/pdf": "attachment.pdf",
                "text/plain": "attachment.txt"]
            let name: String
            if case .string(let value)? = part["filename"] { name = value } else { name = fallback[mediaType] ?? "attachment" }
            guard safeName(name), let type = ChatAttachmentTypeResolver.typeAndMime(forExtension: (name as NSString).pathExtension.lowercased()),
                  type.mime == mediaType else { throw invalidPart }
            return .file(name: name, mediaType: mediaType, bytes: bytes, metadata: metadata)
        }
    }

    private static var invalidPart: AgentContactFailure { .init(code: -32602, message: "Invalid attachment") }
    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func placed(_ said: [Self], places: [Int?], file: (Int) -> Self?) -> [Self] {
        let words = said.filter { !$0.isAttachment }
        guard words.count == 1, case .text(let answer) = words[0] else { return said + places.indices.compactMap(file) }
        let passages = TranscriptPlace.passages(answer, places: places)
        let last = passages.lastIndex { if case .words = $0 { true } else { false } }
        var rest = Substring(answer)
        var parts: [AgentContactPart] = []
        for (index, passage) in passages.enumerated() {
            switch passage {
            case .thing(let index): if let part = file(index) { parts.append(part) }
            case .words where index == last: parts.append(.text(String(rest)))
            case .words(let words):
                var left = words.count { !$0.isWhitespace }
                var end = rest.startIndex
                while left > 0, end < rest.endIndex {
                    if !rest[end].isWhitespace { left -= 1 }
                    end = rest.index(after: end)
                }
                let cut = rest[end...].prefix(while: \.isWhitespace).lastIndex(of: "\n") ?? end
                parts.append(.text(String(rest[..<cut])))
                rest = rest[cut...].dropFirst()
            }
        }
        return parts + said.filter(\.isAttachment)
    }

    public var wire03: [String: Any] {
        switch self {
        case .text(let text): return ["kind": "text", "text": text]
        case .file(let name, let mediaType, let bytes, let metadata):
            return ["kind": "file", "file": ["name": name, "mimeType": mediaType, "bytes": bytes.base64EncodedString()], "metadata": metadata.foundationObject]
        case .data(let value, let metadata): return ["kind": "data", "data": value.foundationObject, "metadata": metadata.foundationObject]
        }
    }

    var attachment: MultimodalAttachment? {
        switch self {
        case .text: return nil
        case .file(let name, let mediaType, let bytes, _):
            return .init(type: mediaType.hasPrefix("image/") ? "image" : "file", base64: bytes.base64EncodedString(),
                         mime: mediaType, name: name, byteSize: bytes.count)
        case .data(let value, _):
            let bytes = (try? JSONEncoder().encode(value)) ?? Data()
            return .init(type: "file", base64: bytes.base64EncodedString(), mime: "application/json", name: "data.txt", byteSize: bytes.count)
        }
    }

    static func carrying(_ said: [Self], _ attachments: [MultimodalAttachment], after commentary: Substring = "", taskID: String,
                         here: Bool, written: [ChatWrittenFileArtifacts.File] = [], jobFolder: URL? = nil) -> (parts: [Self], failures: [String]) {
        var files: [Self] = [], places: [Int?] = [], failures: [String] = []
        let already = commentary.isEmpty ? 0 : TranscriptPlace.written(String(commentary))
        var budget = ReplyBudget()
        for (index, attachment) in attachments.enumerated() {
            do {
                let part = try output(attachment, taskID: taskID, here: here)
                let place = attachment.wordsBefore.map { $0 > already ? $0 - already : 0 }
                if places.isEmpty || place != nil {
                    try budget.measure(placed(said, places: places + [place]) { _ in nil })
                }
                files.append(try budget.fitting(part, at: here ? attachment.path : nil))
                places.append(place)
            } catch { failures.append((attachment.name ?? "attachment \(index + 1)") + ": " + error.localizedDescription) }
        }
        var parts = placed(said, places: places) { files[$0] }
        for (index, file) in written.enumerated() {
            do {
                if index == 0 && places.isEmpty { try budget.measure(parts) }
                let part = Self.file(name: file.name, mediaType: file.mime, bytes: file.bytes,
                                     metadata: .object(["source": .string("agent"), "taskId": .string(taskID)]))
                parts.append(try budget.fitting(part, at: nil))
            } catch { failures.append(file.name + ": " + error.localizedDescription) }
        }
        if let jobFolder {
            do {
                if places.isEmpty && written.isEmpty { try budget.measure(parts) }
                failures += try AgentContactJob.appendFiles(in: jobFolder, taskID: taskID, to: &parts, budget: &budget)
            } catch { failures.append("Job files: \(error.localizedDescription)") }
        }
        return (parts, failures)
    }

    struct ReplyBudget {
        private static let roomForNames = 64 * 1024
        private var bodyBytes = 1
        private var fileBytes = 0

        mutating func measure(_ body: [AgentContactPart]) throws {
            bodyBytes = try body.reduce(1) { try $0 + $1.wireCost }
        }

        mutating func fitting(_ part: AgentContactPart, at path: String?) throws -> AgentContactPart {
            let cost = try part.wireCost
            if bodyBytes + fileBytes + cost <= AgentContactPart.maximumOutputBytes - Self.roomForNames {
                fileBytes += cost
                return part
            }
            let notice = part.named(at: path)
            fileBytes += try notice.wireCost
            return notice
        }
    }

    private var wireCost: Int {
        get throws { try JSONSerialization.data(withJSONObject: wire03).count + 1 }
    }

    private func named(at path: String?) -> Self {
        guard case .file(let name, _, let bytes, _) = self else { return self }
        return Self.named(name, bytes: bytes.count, at: path)
    }

    private static func named(_ name: String, bytes: Int, at path: String?) -> Self {
        .text("[\(name), \(Int64(bytes).formatted(.byteCount(style: .file))), is too large to travel with this reply. "
            + (path.map { "It is on this Mac at \($0)" } ?? "Ask for a smaller copy") + ".]")
    }

    public static func output(_ attachment: MultimodalAttachment, taskID: String, here: Bool = false) throws -> Self {
        let name = attachment.name.flatMap { safeName($0) ? $0 : nil } ?? "attachment"
        let bytes: Data
        if !attachment.base64.isEmpty {
            guard let decoded = Data(base64Encoded: attachment.base64) else { throw invalidPart }
            guard decoded.count <= maximumFileBytes else { return named(name, bytes: decoded.count, at: here ? attachment.path : nil) }
            bytes = decoded
        } else if let path = attachment.path {
            let fd = unsafe open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw AgentContactFailure(code: -32603, message: "The produced file could not be read") }
            defer { close(fd) }
            var info = stat()
            guard unsafe fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalidPart }
            guard info.st_size <= maximumFileBytes else { return named(name, bytes: Int(info.st_size), at: here ? path : nil) }
            var collected = Data(), buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let count = unsafe read(fd, &buffer, buffer.count)
                if count == 0 { break }
                guard count > 0, collected.count + count <= maximumFileBytes else { throw invalidPart }
                collected.append(contentsOf: buffer.prefix(count))
            }
            bytes = collected
        } else { throw invalidPart }
        return .file(name: name, mediaType: attachment.mime, bytes: bytes,
                     metadata: .object(["source": .string("agent"), "taskId": .string(taskID)]))
    }
}
