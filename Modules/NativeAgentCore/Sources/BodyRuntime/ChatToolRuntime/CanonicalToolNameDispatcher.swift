import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `CanonicalToolNameDispatcher.swift` | Canonical tool names and their folded app action IDs |

public enum CanonicalToolNameDispatcher {
    public static func canonical(_ name: String) -> String {
        ToolNameAliases.canonical(name)
    }

    public static func actionResult(_ reply: JSONValue, action: String) -> JSONValue {
        guard case .object(let envelope) = reply, envelope["action"] == .string(action), let result = envelope["result"] else { return reply }
        guard case .object(var fields) = result else { return result }
        for key in ToolResult.worldReceiptFields { if let value = envelope[key] { fields[key] = value } }
        return .object(fields)
    }

    static func doorAction(_ tool: String, turn: Turn) throws -> String? {
        let trimmed = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        let action = trimmed.lowercased()
        if action.contains(".") {
            return try AppActionBinding.action(input: ["action": .string(action)], turn: turn) != nil ? action : nil
        }
        guard !action.isEmpty, !SwiftToolDispatcher.nativeCanonicalToolNames.contains(action) else { return nil }
        let authored = ToolNameAliases.authoredAction(trimmed)
        return try AppActionBinding.action(input: ["action": .string(authored)], turn: turn) != nil ? authored : nil
    }

    static func readsInboxOrAnswersApproval(tool: String, input: [String: JSONValue], turn: Turn) throws -> Bool {
        let name = canonical(tool)
        let input = ToolNameAliases.doorCall(name, input)
        let arguments: [String: JSONValue]
        if name == "inbox" {
            arguments = input
        } else {
            guard name == "app" else { return false }
            if let script = input["script"], script != .null, script != .string("") { return false }
            if let actions = input["actions"], actions != .null { return false }
            if let binding = try AppActionBinding.action(input: input, turn: turn) {
                guard binding.tool == "inbox" else { return false }
                switch input["args"] {
                case .object(let args)?: arguments = binding.arguments(args)
                case nil, .null?: arguments = binding.arguments([:])
                default: return false
                }
            } else {
                func text(_ key: String) -> String { JSONValue.trimmedScalarTextOrEmpty(input[key]) }
                return text("page").lowercased() == "inbox" && text("action").isEmpty && text("find").isEmpty
            }
        }
        switch arguments["verb"]?.stringValue {
        case "list", "read", "archive", "dismiss", "not_now": return true
        case "act":
            guard let action = arguments["action"]?.stringValue else { return false }
            return ["approve", "approve_task", "reject"].contains(InboxActionVocabulary.normalizedAction(action))
        default: return false
        }
    }
}
