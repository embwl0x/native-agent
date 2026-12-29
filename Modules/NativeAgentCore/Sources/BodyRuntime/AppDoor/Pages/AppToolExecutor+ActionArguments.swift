import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppToolExecutor+ActionArguments.swift` | Shared argument binding and normalization |

extension AppToolExecutor {
    static func normalizedCallArguments(_ action: AppAction, _ given: [String: JSONValue], schema: JSONValue?,
        recordShims: Bool = true) throws -> [String: JSONValue] {
        try normalizedBoundArguments(action, AppActions.boundArguments(action, given, schema: schema).args, schema: schema, recordShims: recordShims)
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
            if let word = normalized["format"]?.stringValue, !action.authored,
               schema.objectValue?["properties"]?.objectValue?["format"]?.objectValue?["enum"]?.arrayValue == LeavingFormat.names.map(JSONValue.string),
               let format = LeavingFormat(spelling: word) { normalized["format"] = .string(format.rawValue) }
            if action.id == "ability.save" {
                for key in ["params", "reach", "face"] { normalized[key] = given[key] }
            }
            if ["queue.add", "queue.update"].contains(action.id) { normalized["needs"] = given["needs"] }
            if action.id == "queue.add" {
                for key in ["when", "until", "wait_for"] { normalized[key] = given[key] }
            }
            if action.id == "desk.wait" { normalized["on"] = given["on"] }
            if action.id == "queue.update" {
                for key in ["action", "say", "until", "when", "wait_for"] { normalized[key] = given[key] }
                for key in ["aim", "best"] where given[key] == .null { normalized[key] = .null }
            }
            if action.id == "desk.blocked_on" { normalized["blocked_on"] = given["blocked_on"] }
            if action.id == "desk.defer" { normalized["until"] = given["until"] }
            let now = Date()
            for (key, property) in schema.objectValue?["properties"]?.objectValue ?? [:] {
                guard let text = normalized[key]?.stringValue, let field = property.objectValue else { continue }
                let format = field["format"]?.stringValue, dated = format == "date" || format == "date-time"
                let since = key == "since" && field["enum"] == nil && !action.authored
                let back = since ? Self.lookBack(text) : nil
                guard let start = back.map({ Date(timeIntervalSince1970: ((now.timeIntervalSince1970 - $0) / 60).rounded(.down) * 60) })
                        ?? (since && format == "date-time" ? NativeTimestampFormat.parseCalendarDay(text) : nil)
                        ?? (dated ? NativeTimestampFormat.dateWordWindow(text, now: now)?.start : nil) else { continue }
                normalized[key] = .string(format == "date" ? NativeTimestampFormat.calendarDay(start) : NativeTimestampFormat.plainZulu(start))
            }
            if action.id == "permissions.request", let raw = normalized["capability"]?.stringValue,
               let target = SystemPermissionPreflight.grantTarget(raw) { normalized["capability"] = .string(target) }
            if action.id == "permissions.request", case .array(let extra)? = normalized["also_needed"] {
                normalized["also_needed"] = .array(extra.map { $0.stringValue.flatMap(SystemPermissionPreflight.grantTarget).map(JSONValue.string) ?? $0 })
            }
            return normalized
        }
        return normalize(given, shims: recordShims)
    }

    static func resolvingConversation(_ args: [String: JSONValue], action: AppAction, properties: [String: JSONValue],
                                      dataRoot: URL) throws -> [String: JSONValue] {
        var resolved = args
        for (key, value) in args {
            guard case .string(let given) = value, !given.isEmpty else { continue }
            let acceptsTitle = properties[key].flatMap(ThingArgument.kind) == ConversationEntry.kind
            guard acceptsTitle || key == "session_id" else { continue }
            if action.id == "chat.stop", given.lowercased() == "others" { continue }
            let id = try conversationID(given, key: key, acceptsTitle: acceptsTitle, action: action, dataRoot: dataRoot)
            resolved[key] = .string(id)
        }
        return resolved
    }

    private static func conversationID(_ given: String, key: String, acceptsTitle: Bool, action: AppAction, dataRoot: URL) throws -> String {
        let acceptsPrefix = key == "session_id" && given.count < 36
        guard acceptsTitle || acceptsPrefix else { return given }
        let index = try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        let activeOnly = action.id != "chat.export" && (["chat_session", "chat_post", "chat_reply"].contains(action.tool)
            || ["chat.send", "chat.draft", "chat.scratch"].contains(action.id))
        func resolved(_ id: String) throws -> String {
            if activeOnly, index.byID[id] == nil || index.byID[id]?["archived"] == .bool(true) {
                throw ToolFailureError(ChatSessionCommands.archivedDetail, argumentPath: "args." + key, effects: .none, code: "archived_session")
            }
            return id
        }
        if index.byID[given] != nil { return try resolved(given) }
        let titles = SessionConversation.titled(given, in: index.rows)
        guard acceptsPrefix || activeOnly || !titles.isEmpty else { return given }
        let archive = try ArchivedConversations.now(dataRoot: dataRoot)
        if archive.latest[given] != nil { return try resolved(given) }
        if acceptsTitle, let match = titles.first {
            guard titles.count == 1 else {
                throw ToolFailureError(SessionConversation.ambiguousTitle(titles.count), argumentPath: "args." + key, effects: .none, code: "ambiguous_title")
            }
            guard let id = match["id"]?.stringValue, NativeAgentChatSessionID.normalizedPathComponent(id) == id else { throw CocoaError(.fileReadCorruptFile) }
            return id
        }
        guard acceptsPrefix else { return given }
        let ids = Set(index.byID.keys).union(archive.transcripts.files.keys).filter { $0.lowercased().hasPrefix(given.lowercased()) }
        let named = !titles.isEmpty
        guard ids.count <= 1 || named else {
            throw ToolFailureError("\(given) begins \(ids.count) conversation ids\(ids.count <= 6 ? ": " + ids.sorted().joined(separator: ", ") : ""). Give more of the id. Nothing ran.",
                argumentPath: "args.session_id", effects: .none)
        }
        let idShaped = given.count >= 8 && given.allSatisfy { $0.isHexDigit || $0 == "-" }
        guard !ids.isEmpty || !idShaped else {
            throw ToolFailureError("No conversation id begins \(given). chat.list lists them with their ids. Nothing ran.",
                argumentPath: "args.session_id", effects: .none)
        }
        guard ids.count == 1, let id = ids.first, !named || idShaped else { return given }
        return try resolved(id)
    }

    static func projectArgumentPaths(_ receipt: inout [String: JSONValue], action: AppAction) {
        func project(_ fields: inout [String: JSONValue]) {
            guard let path = fields["argument_path"]?.stringValue else { return }
            if path == "$" { fields["argument_path"] = .string("args"); return }
            guard path.hasPrefix("$.") else { return }
            let tail = path.dropFirst(2)
            let name = tail.prefix { $0 != "." && $0 != "[" }
            let key = action.rename.first { $0.value == name }?.key ?? String(name)
            fields["argument_path"] = .string("args." + key + String(tail.dropFirst(name.count)))
        }
        project(&receipt)
        if case .object(var remedy)? = receipt["remedy"] {
            project(&remedy)
            receipt["remedy"] = .object(remedy)
        }
        if case .array(let errors)? = receipt["argument_errors"] {
            receipt["argument_errors"] = .array(errors.map { error in
                guard case .object(var fields) = error else { return error }
                project(&fields)
                return .object(fields)
            })
        }
    }

    static func doorValidationArgs(_ action: AppAction, _ args: [String: JSONValue]) -> [String: JSONValue] {
        action.id == "setting.set" ? args.merging(["because": .string("")]) { _, check in check } : args
    }
}
