import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoorCorrection.swift` | A refused call that changed nothing and names one of its own arguments keeps the rest; the next round's answer to that argument completes it |

struct DoorCorrection {
    typealias Fields = [String: JSONValue]
    private let action: String
    private let call: Fields
    private let path: [String]
    private let check: Int?

    init?(_ sent: Fields, result: JSONValue, turn: Turn) {
        var call = ToolNameAliases.doorCall("app", sent)
        guard let id = call["action"]?.stringValue,
              call.keys.allSatisfy({ ["action", "args", "expected_version", "because", "__session_id"].contains($0) }),
              var held = call["args"]?.objectValue, !held.isEmpty, held["preview"] == nil,
              let outer = result.objectValue, outer["effects"] == .string("none"), ToolResult(result).carriesFailureEvidence,
              let action = try? AppActions.action(id, dataRoot: turn.dataRoot, turn: turn),
              action.reaches <= .write, action.reach == .agent, !action.irreversible, !action.isPersonOwned,
              action.secretArgs.allSatisfy({ held[$0] == nil }),
              let fields = try? action.arguments.projection(action).schema.objectValue?["properties"]?.objectValue else { return nil }
        var asked = (outer["argument_path"]?.nonblankString ?? outer["result"]?.objectValue?["argument_path"]?.nonblankString)?[...] ?? ""
        for prefix in ["args.", "$."] where asked.hasPrefix(prefix) { asked.removeFirst(prefix.count) }
        var check: Int?
        if asked.last == "]", let open = asked.firstIndex(of: "["), !asked.contains(".") {
            check = Int(asked[asked.index(after: open)...].dropLast())
            guard check != nil else { return nil }
            asked = asked[..<open]
        }
        let path = asked.split(separator: ".").map(String.init)
        guard let first = path.first, fields[first] != nil, !asked.contains("[") else { return nil }
        _ = AppAction.understand(id, &held)
        call["args"] = .object(held)
        self.action = id
        self.call = call
        self.path = path
        self.check = check
    }

    func asking(in result: JSONValue) -> JSONValue {
        guard case .object(var fields) = result, fields["next_call"]?.objectValue == nil else { return result }
        let name = check.map { "\(path[0]) for entry \($0) alone" } ?? path.joined(separator: ".")
        let ask = "I kept the rest. Call \(action) next with just \(name), or null to drop it."
        let told = fields["remedy"]?.objectValue?["instruction"]?.nonblankString
        fields["remedy"] = .object(["kind": .string("fix_args"), "instruction": .string([told, ask].compactMap { $0 }.joined(separator: " "))])
        for key in ["guide", "argument_form"] { fields[key] = nil }
        return .object(fields)
    }

    func answering(_ input: Fields) -> Fields {
        let answer = ToolNameAliases.doorCall("app", input)
        guard answer["action"] == .string(action), answer.keys.allSatisfy({ ["args", "action"].contains($0) }),
              let args = answer["args"]?.objectValue, args.count == 1, let (key, value) = args.first,
              var held = call["args"]?.objectValue else { return input }
        let index: Int
        if key == path.joined(separator: ".") { index = path.count - 1 }
        else if let level = path.firstIndex(of: key) { index = level }
        else { return input }
        func replacing(_ old: JSONValue?, with value: JSONValue, at depth: Int) -> JSONValue {
            guard depth < path.count else { return value }
            let name = path[depth]
            let part: JSONValue
            if depth <= index || value.objectValue == nil { part = value }
            else if let child = value.objectValue?[name], value.objectValue?.count == 1 { part = child }
            else { return value }
            var object = old?.objectValue ?? [:]
            let next = replacing(object[name], with: part, at: depth + 1)
            object[name] = next == .null ? nil : next
            return .object(object)
        }
        let root = path[0]
        if let check, value == .null {
            guard var entries = held[root]?.arrayValue, entries.indices.contains(check) else { return input }
            entries.remove(at: check)
            held[root] = entries.isEmpty ? nil : .array(entries)
        } else if let check, var entries = held[root]?.arrayValue, entries.indices.contains(check),
                  let replacement = value.arrayValue.map({ $0.count == 1 ? $0[0] : nil }) ?? value {
            entries[check] = replacement
            held[root] = .array(entries)
        } else {
            let whole = replacing(held[root], with: value, at: 1)
            held[root] = whole == .null ? nil : whole
        }
        var completed = call
        completed["__session_id"] = nil
        completed["args"] = .object(held)
        return completed
    }
}
