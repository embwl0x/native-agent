import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+ActionArguments.swift` | Shared argument binding and normalization |

extension AppToolExecutor {
    static func normalizedCallArguments(_ action: AppAction, _ given: [String: JSONValue], schema: JSONValue?,
        recordShims: Bool = true) -> [String: JSONValue] {
        normalizedBoundArguments(action, AppActions.boundArguments(action, given, schema: schema).args, schema: schema, recordShims: recordShims)
    }

    static func retainsRawArgumentValues(_ action: AppAction) -> Bool {
        action.id == "desk.close" || MacContactsExecutor.parameters(for: action.tool) != nil
    }

    static func normalizedBoundArguments(_ action: AppAction, _ given: [String: JSONValue], schema: JSONValue?,
        recordShims: Bool = true) -> [String: JSONValue] {
        if retainsRawArgumentValues(action) { return given }
        guard let schema else { return given }
        func normalize(_ given: [String: JSONValue], shims: Bool) -> [String: JSONValue] {
            var normalized = ToolArguments.normalized(given, schema: schema,
                preserving: ["ability.save", "sense.make"].contains(action.id) ? ["learned", "choices"] : [], recordShims: shims)
            if action.id == "ability.save" {
                // Null clears params; malformed headers must reach their owner.
                for key in ["params", "reach", "face"] { normalized[key] = given[key] }
            }
            if action.id == "queue.update" {
                // Omission keeps a field; explicit null clears it.
                for key in ["action", "say", "until", "when", "wait_for"] { normalized[key] = given[key] }
            }
            // Desk clear/set admission judges the caller's string, not a coerced number. Keep the same raw value for door validation and re-entry.
            if action.id == "desk.blocked_on" { normalized["blocked_on"] = given["blocked_on"] }
            if action.id == "desk.defer" { normalized["until"] = given["until"] }
            let now = Date()
            for (key, property) in schema.objectValue?["properties"]?.objectValue ?? [:] {
                guard let format = property.objectValue?["format"]?.stringValue, format == "date" || format == "date-time",
                      let text = normalized[key]?.stringValue, let period = NativeTimestampFormat.dateWordWindow(text, now: now) else { continue }
                normalized[key] = .string(format == "date" ? NativeTimestampFormat.calendarDay(period.start) : NativeTimestampFormat.plainZulu(period.start))
            }
            // This door asks for macOS grants, so a bare grant name is that grant's card target; a bare name on card.request means a Trust category.
            if action.id == "permissions.request", let raw = normalized["capability"]?.stringValue,
               let target = SystemPermissionPreflight.grantTarget(raw) { normalized["capability"] = .string(target) }
            if action.id == "permissions.request", case .array(let extra)? = normalized["also_needed"] {
                normalized["also_needed"] = .array(extra.map { $0.stringValue.flatMap(SystemPermissionPreflight.grantTarget).map(JSONValue.string) ?? $0 })
            }
            return normalized
        }
        return normalize(given, shims: recordShims)
    }

    static func resolvingConversationPrefix(_ args: [String: JSONValue], dataRoot: URL) throws -> [String: JSONValue] {
        guard case .string(let given)? = args["session_id"], !given.isEmpty, given.count < 36 else { return args }
        let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        let archived = try Array(ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot).keys)
        let ids = Array(Set(rows.compactMap { $0["id"]?.stringValue } + archived).filter { $0.lowercased().hasPrefix(given.lowercased()) })
        let named = rows.contains { $0["id"]?.stringValue == given || $0["title"]?.stringValue?.compare(given, options: .caseInsensitive) == .orderedSame }
        guard ids.count <= 1 || named || archived.contains(given) else {
            throw ToolFailureError("\(given) begins \(ids.count) conversation ids\(ids.count <= 6 ? ": " + ids.sorted().joined(separator: ", ") : ""). Give more of the id. Nothing ran.",
                argumentPath: "args.session_id", effects: .none)
        }
        let idShaped = given.count >= 8 && given.allSatisfy { $0.isHexDigit || $0 == "-" }
        guard !ids.isEmpty || !idShaped else {
            throw ToolFailureError("No conversation id begins \(given). chat.list lists them with their ids. Nothing ran.",
                argumentPath: "args.session_id", effects: .none)
        }
        guard ids.count == 1, !named || idShaped else { return args }
        return args.merging(["session_id": .string(ids[0])]) { $1 }
    }

    static func doorValidationArgs(_ action: AppAction, _ args: [String: JSONValue]) -> [String: JSONValue] {
        action.id == "setting.set" ? args.merging(["because": .string("")]) { _, check in check } : args
    }
}
