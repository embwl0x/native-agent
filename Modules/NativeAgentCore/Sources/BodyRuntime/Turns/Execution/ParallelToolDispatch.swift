import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `ParallelToolDispatch.swift` | Group adjacent independent reads, including catalogue searches and named steps, in proposal order |

public enum ParallelToolDispatch {
    static let maxConcurrentPerIteration = 4

    private static let certifiedBundledAppReads: [String: String] = [
        "mail.recent": "native-mail",
        "mail.search": "native-mail",
        "messages.recent": "native-messages",
        "notes.search": "native-notes",
    ]

    private static func visibleCall(_ input: [String: JSONValue]) -> [String: JSONValue] {
        input.filter { key, value in
            !key.hasPrefix("__") && value != .null && !((key == "step" || key == "say") && value.stringValue != nil)
        }
    }

    static func asked(_ input: [String: JSONValue]) -> [String: JSONValue] {
        var asked = visibleCall(input)
        if let steps = asked["actions"]?.arrayValue {
            asked["actions"] = .array(steps.map { step in step.objectValue.map { .object(visibleCall($0)) } ?? step })
        }
        return asked
    }

    static func isFind(_ input: [String: JSONValue]) -> Bool {
        input["find"]?.trimmedString != nil && input["__undo_receipt"] == nil && visibleCall(input).count == 1
    }

    static func singleAppAction(_ input: [String: JSONValue]) -> (action: String, normalized: [String: JSONValue])? {
        let normalized = ToolNameAliases.doorCall("app", input)
        guard normalized["__undo_receipt"] == nil else { return nil }
        let present = visibleCall(normalized)
        guard let action = present["action"]?.trimmedString?.lowercased() else { return nil }
        guard present["preview"] == nil || present["preview"] == .bool(false) else { return nil }
        guard present["script"] == nil || present["script"] == .string("") else { return nil }
        guard present["args"] == nil || present["args"]?.objectValue != nil else { return nil }
        guard present.keys.allSatisfy({ ["action", "args", "because", "preview", "script"].contains($0) }) else { return nil }
        return (action, normalized)
    }

    public static func isParallelSafe(
        internalToolName name: String, input: [String: JSONValue] = [:], turn: Turn?, parts: AppActionBinding.PartLookup? = nil
    ) -> Bool {
        do {
            guard try PermissionLaw.toolClass(name, input: input, turn: turn, parts: parts) == .read else { return false }
            let canonical = ToolNameAliases.canonical(name)
            if canonical == "git_diff" { return false }
            if canonical == "mac_calendar_list_upcoming" { return true }
            if canonical == "mac_reminders_list_due_today" {
                return try AppActionBinding.binding("authored.due-reminders", turn: turn, parts: parts)?.bundled == true
            }
            if canonical == "app" {
                if isFind(input) { return true }
                guard let single = singleAppAction(input),
                      let part = certifiedBundledAppReads[single.action],
                      let binding = try AppActionBinding.action(input: single.normalized, turn: turn, parts: parts) else { return false }
                return binding.bundled && binding.tool == part && binding.fixedInput["verb"] == .string(single.action)
                    && binding.read && binding.toolClass == .read
            }
            return [.core, .fileOps].contains(AppActionBinding.declaredBucket(canonical) ?? .unclassified)
        } catch {
            TurnTraceBus.fireFromContext(kind: "tool.parallel_classification_unavailable", payload: .object([
                "tool": .string(name), "failure": .string(error.localizedDescription),
                "detail": .string("Concurrent scheduling is unverified. The action still requires its checked admission.")]), turn: turn)
            return false
        }
    }

    enum ExecutionGroup: Equatable {
        case concurrent(Range<Int>)
        case sequential(Int)
    }

    static func plan(_ safe: [Bool]) -> [ExecutionGroup] {
        var groups: [ExecutionGroup] = []
        var start = 0
        while start < safe.count {
            var end = start + 1
            if safe[start] {
                while end < safe.count && safe[end] { end += 1 }
            }
            groups.append(end == start + 1 ? .sequential(start) : .concurrent(start..<end))
            start = end
        }
        return groups
    }
}
