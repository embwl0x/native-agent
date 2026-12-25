import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `LocalToolImage+Reads.swift` | Picture reads that have not fetched pixels yet travel together as one ordered app call, retaining each file's own view |

extension LocalToolImage {
    package static func readMayDraw(_ input: [String: JSONValue], resolved: URL? = nil, takesImages: Bool = true) -> Bool {
        if input["paths"]?.arrayValue != nil || input["interval"]?.arrayValue != nil || input["path"]?.stringValue?.hasPrefix(FileSystemActions.Original.prefix) == true { return true }
        guard input["raw"] != .bool(true), input["query"]?.trimmedString == nil,
              let path = input["path"]?.stringValue else { return false }
        if (resolved == nil && input["match"]?.stringValue != nil) || input["crop"]?.arrayValue != nil || input["at"]?.doubleValue != nil { return true }
        let file = resolved ?? URL(fileURLWithPath: path)
        if VerifiedImageRead.isImagePath(file) { return takesImages }
        guard let kind = FileReadSourceMaterial.kind(of: file), kind != .picture, kind != .sound else { return false }
        if kind == .movie, input["offset"]?.integerValue ?? 0 == 0 {
            return ["version", "position", "start_line", "max_lines"].allSatisfy { (input[$0] ?? .null) == .null }
        }
        return ["offset", "version", "position", "max_bytes", "start_line", "max_lines"].allSatisfy { (input[$0] ?? .null) == .null }
    }

    static func deferred(_ input: [String: JSONValue], path: String) -> JSONValue {
        var args = input.filter { ["at", "crop", "interval", "offset", "version", "after", "start_line", "max_lines", "max_bytes", "position", "raw", "wrong", "why"].contains($0.key) && $0.value != .null }
        if input["paths"] != nil || input["sheet"] == .bool(true) { args = input }
        else { args["path"] = .string(path) }
        var fields: [String: JSONValue] = ["status": .string("ok"), "image_pixels": .bool(false), "read_only": .bool(true)]
        continuing([.object(["action": .string("files.read"), "args": .object(args)])], in: &fields)
        return .object(fields)
    }

    package static func pending(_ value: JSONValue) -> [JSONValue]? {
        guard let fields = value.objectValue else { return nil }
        let body = fields["pending_pictures"] == nil ? fields["result"]?.objectValue ?? fields : fields
        guard body["pending_pictures"] != nil,
              let actions = body["next_call"]?.objectValue?["input"]?.objectValue?["actions"]?.arrayValue,
              Int64(actions.count) == body["pending_pictures"]?.integerValue, !actions.isEmpty,
              actions.allSatisfy({ action in
                  guard let entry = action.objectValue, entry.count == 2, entry["action"] == .string("files.read") else { return false }
                  let args = entry["args"]?.objectValue
                  return args?["path"]?.stringValue != nil || args?["paths"]?.arrayValue?.isEmpty == false
              }) else { return nil }
        return actions
    }

    package static func collecting(_ value: JSONValue, into actions: inout [JSONValue]) -> JSONValue {
        guard let pending = pending(value), var fields = value.objectValue else { return value }
        actions += pending
        if fields["pending_pictures"] == nil, var body = fields["result"]?.objectValue {
            body["next_call"] = nil
            fields["result"] = .object(body)
        } else { fields["next_call"] = nil }
        return .object(fields)
    }

    package static func continuing(_ actions: [JSONValue], in fields: inout [String: JSONValue]) {
        guard !actions.isEmpty else { return }
        fields["has_more"] = .bool(true)
        fields["pending_pictures"] = .int(Int64(actions.count))
        fields["next_call"] = .object(["tool": .string("app"), "input": .object(["actions": .array(actions)])])
    }
}
