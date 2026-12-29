import Synchronization
import Foundation
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ToolNameAliases.swift` | `ToolNameAliases`: one public argument/schema projection |


public enum ToolNameAliases {
    public static let foldedTools: [String: String] = {
        var out: [String: String] = [:]
        for (tool, id) in foldedEntries.map({ ($0.key, $0.value) })
            + chromeVerbs.map({ ("browser.chrome_\($0)", "chrome.\($0)") }) {
            if let kept = out[tool] {
                nativeLog("ToolNameAliases: %@ is folded twice; its first action, %@, is kept", tool, kept)
            } else {
                out[tool] = id
            }
        }
        return out
    }()

    private static let foldedEntries: KeyValuePairs<String, String> = [
        "time_now": "time.now", "context_expand": "context.expand", "inner_state": "mind.inner_state",
        "agent_introspect": "agent.introspect",
        "recent_trace_summary": "trace.recent", "trace_receipts": "trace.receipts", "trace_usage": "trace.usage", "trace_calls": "trace.calls",
        "desk_read": "desk.read", "desk_add_item": "desk.add", "desk_set_status": "desk.set_status", "desk_wait": "desk.wait",
        "desk_update_item": "desk.update", "desk_note": "desk.note", "desk_add_ref": "desk.add_ref",
        "desk_set_cadence": "desk.set_cadence", "desk_set_notify": "desk.set_notify", "desk_close": "desk.close",
        "desk_blocked_on": "desk.blocked_on",
        "desk_defer": "desk.defer", "desk_nag_control": "desk.nag",
        "desk_work_log": "desk.work_log",
        "scheduler_list_jobs": "schedule.list", "scheduler_create_job": "schedule.create", "scheduler_cancel_job": "schedule.cancel",
        "recall_memory": "memory.recall", "commit_memory": "memory.commit",
        "forget_memory": "memory.forget", "memory_proposals_pending": "memory.proposals",
        "memory_proposal_review": "memory.review", "search_kg": "graph.search",
        "scratchpad_read": "chat.scratch_read",
        "bot_list": "bot.list", "bot_create": "bot.create", "bot_update": "bot.update", "bot_learn": "bot.learn", "bot_pause": "bot.pause",
        "bot_delete": "bot.delete", "bot_run_once": "bot.run_once", "bot_ask": "bot.ask",
        "shelf_read": "bot.replies", "shelf_entry": "bot.reply",
        "get_persona_doc": "persona.doc", "persona_read": "persona.read", "persona_write": "persona.write",
        "persona_append_section": "persona.append", "persona_rest": "persona.rest",
        "studio_consult": "studio.consult", "studio_consult_read": "studio.consult_read",
        "studio_journal": "studio.journal", "studio_journal_amend": "studio.amend", "studio_recall": "studio.recall",
        "studio_shelf_read": "studio.shelf", "studio_shelf_set": "studio.shelf_set", "studio_canon": "studio.canon",
        "studio_canon_resolve": "studio.canon_resolve", "dream_diary_read": "mind.dream_diary",
        "agent_contacts": "agent.contacts", "agent_message": "agent.message", "agent_read": "agent.read",
        "agent_connect": "agent.connect", "agent_cancel": "agent.cancel", "delegation_status": "agent.jobs",
        "mail_save_attachment": "mail.save_attachment",
        "mac_calendar_list_upcoming": "calendar.upcoming", "mac_calendar_calendars": "calendar.calendars",
        "mac_calendar_free_busy": "calendar.free_busy", "mac_calendar_create_event": "calendar.create",
        "mac_calendar_modify_event": "calendar.modify", "mac_calendar_delete_event": "calendar.delete",
        "mac_reminders_list_due_today": "reminders.due_today", "mac_reminders_query": "reminders.query", "mac_reminders_lists": "reminders.lists",
        "mac_reminders_read": "reminders.read", "mac_reminders_create": "reminders.create",
        "mac_reminders_update": "reminders.update", "mac_reminders_complete": "reminders.complete",
        "mac_reminders_delete": "reminders.delete",
        "mac_reminders_list_rename": "reminders.list_rename", "mac_reminders_list_create": "reminders.list_create",
        "contacts_search": "contacts.search", "contacts_create_or_update": "contacts.save",
        "contacts_delete": "contacts.delete",
        "mac_notify": "notify.mac", "mobile_notify": "notify.phone", "phone_request": "phone.request",
        "image_generate": "image.generate",
        "read_file": "files.read", "list_dir": "files.list", "file_info": "files.info", "file_excerpt": "files.excerpt", "grep": "files.grep",
        "write_file": "files.write", "move_file": "files.move", "copy_file": "files.copy", "trash_file": "files.trash", "apply_patch": "files.patch",
            "mac_spotlight_search": "files.spotlight",
        "shell": "shell.run", "bash": "shell.bash", "git_status": "git.status",
        "git_diff": "git.diff", "git_log": "git.log", "repo_dirty_summary": "git.summary",
        "swift_build": "swift.build", "swift_test": "swift.test",
        "remote_node_list": "node.list", "remote_node_execute": "node.run",
        "restart_app": "app.restart", "install_app": "app.install",
        "read_page": "web.read", "web_search": "web.search",
        "maps_route": "maps.route",
        "maps_search": "maps.search",
        "browser.status": "browser.status", "browser.open_url": "browser.open", "browser.read_text": "browser.text",
        "browser.read_links": "browser.links", "browser.screenshot": "browser.screenshot",
        "browser.chrome_setup": "chrome.setup", "browser.chrome_status": "chrome.status",
        "search_chat_history": "chat.search",
        "read_chat_message": "chat.message", "chat_reply": "chat.reply",
        "tool_result_page": "result.page",
        "screen": "mac.look", "point": "mac.point", "act": "mac.act", "go": "mac.go", "wait": "mac.wait", "read": "mac.read",
        "menu": "mac.menu", "menu_press": "mac.menu_press", "clipboard_read": "mac.clipboard_read",
        "clipboard_write": "mac.clipboard_write", "system_info": "mac.system_info", "mac_volume": "mac.volume", "activity_query": "mac.activity",
        "mac_screenshot_save": "mac.screenshot_save", "mac_location": "mac.location", "location_read": "location.read",
        "context_lookup": "capabilities.lookup", "request_interaction": "card.request",
        "artifact_find": "artifact.find", "work_context": "work.context",
    ]

    public static func actionKey(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static let doorArgNames: [String: [String: String]] = [
        "list_dir": ["max_entries": "limit"], "grep": ["max_results": "limit"], "file_excerpt": ["max_lines": "limit"],
        "git_status": ["cwd": "path"], "git_log": ["cwd": "path"], "git_diff": ["cwd": "path", "path": "file"],
        "repo_dirty_summary": ["cwd": "path", "log_limit": "limit"],
        "agent_connect": ["name": "agent"],
    ]

    public static let appDoorKeys: Set<String> = ["page", "item", "action", "args", "actions", "preview", "expected_version", "find", "script",
                                                  "because", "step", "say"]
    public static let stepLimit = 80
    public static let retiredAppKeys: Set<String> = ["expect", "as", "cleanup", "then_say", "with"]

    public static let appReaderKeys: Set<String> = ["page", "item", "find"]
    public static let addressWords: Set<String> = ["id", "item", "handle"]

    public static func withoutEmptyScript(_ input: [String: JSONValue]) -> [String: JSONValue] {
        switch input["script"] {
        case .null?: input.filter { $0.key != "script" }
        case .string(let script)? where script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty: input.filter { $0.key != "script" }
        default: input
        }
    }

    public static func doorCall(_ tool: String, _ input: [String: JSONValue]) -> [String: JSONValue] {
        guard canonical(tool) == "app", case .string(let action)? = input["action"],
              !action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return input }
        let binding = AppActionBinding.declaredBinding(action)
        let declared = binding?.declaredArguments ?? []
        if case .object(var args)? = input["args"], binding != nil {
            var call = input
            for key in ["preview", "expected_version", "because", "step"] where call[key] == nil && !declared.contains(key) {
                if let value = args.removeValue(forKey: key) { call[key] = value }
            }
            guard args.count != input["args"]?.objectValue?.count else { return input }
            call["args"] = .object(args)
            return call
        }
        guard input["args"] == nil || input["args"] == .null else { return input }
        var taken = appReaderKeys.intersection(declared)
        taken.formUnion(declared.intersection(["because", "step", "say"]))
        if declared.intersection(addressWords).count == 1 { taken.insert("item") }
        taken.formUnion(retiredAppKeys.intersection(declared))
        let own = appDoorKeys.union(retiredAppKeys).subtracting(taken)
        let args = input.filter { !own.contains($0.key) && !$0.key.hasPrefix("__") }
        if args.isEmpty, actionKey(action) == "find", input["actions"] == nil, input["script"] == nil, case .string(let words)? = input["find"] {
            var call = input
            call["find"] = nil
            call["args"] = .object(["query": .string(words)])
            return call
        }
        guard !args.isEmpty else { return input }
        var call = input.filter { own.contains($0.key) || $0.key.hasPrefix("__") }
        call["args"] = .object(args)
        return call
    }

    public static func retiredKeys(in call: [String: JSONValue]) -> [String] {
        let declared = call["action"]?.stringValue.flatMap { AppActionBinding.declaredBinding($0) }?.declaredArguments ?? []
        return retiredAppKeys.filter { (call[$0] ?? .null) != .null && !declared.contains($0) }.sorted()
    }

    package static func retiredStepKeys(in step: [String: JSONValue]) -> Set<String> {
        func borrowed(_ value: JSONValue) -> Set<String> {
            switch value {
            case .object(let fields):
                if fields.count == 1, let (key, path) = fields.first, ["found", "only"].contains(key), path.stringValue != nil { return [key] }
                return fields.values.reduce(into: []) { $0.formUnion(borrowed($1)) }
            case .array(let items): return items.reduce(into: []) { $0.formUnion(borrowed($1)) }
            default: return []
            }
        }
        let call = normalizedBatchStep(step)
        return (batchTextKeys + ["args"]).reduce(into: Set(retiredKeys(in: call))) { $0.formUnion(borrowed(call[$1] ?? .null)) }
    }

    public static func scriptInstead(of keys: [String]) -> String {
        "app takes no \(keys.joined(separator: ", ")): to use, check or answer from a call's result, send the calls as one script, "
            + "such as script:\"const found = app.chat.search({query:'lease'}); return {say: found.hits.length + ' messages mention it.'};\"."
    }

    public static func stepWords(_ name: String, input: JSONValue) -> String? {
        guard canonical(name) == "app", case .object(let given) = input,
              case .string(let raw)? = doorCall(name, given)["step"] else { return nil }
        guard let line = raw.split(whereSeparator: \.isNewline).lazy.map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty })
        else { return nil }
        guard line.count > stepLimit else { return line }
        return String(TextBoundary.words(line.prefix(stepLimit - 1))) + "…"
    }

    public static func sayWords(_ name: String, input: [String: JSONValue]) -> String? {
        guard canonical(name) == "app" else { return nil }
        let call = doorCall(name, input)
        let words = (call["actions"]?.arrayValue ?? []).map { $0.objectValue.flatMap { normalizedBatchStep($0)["say"]?.trimmedString } }
            + [call["say"]?.trimmedString]
        let said = words.compactMap { $0 }
        return said.isEmpty ? nil : said.joined(separator: "\n\n")
    }

    package static let batchTextKeys = ["page", "item", "find", "expected_version"]

    package static func normalizedBatchStep(_ input: [String: JSONValue]) -> [String: JSONValue] {
        var call = input
        if call["expected_version"] == .null { call["expected_version"] = nil }
        call = doorCall("app", call)
        for key in batchTextKeys where call[key] == .null { call[key] = nil }
        return call
    }

    public static func doorArgs(_ tool: String, _ input: [String: JSONValue]) -> [String: JSONValue] {
        renamed(input, doorArgNames[tool] ?? [:])
    }

    public static func hostArgs(_ tool: String, _ args: [String: JSONValue]) -> [String: JSONValue] {
        renamed(args, Dictionary(uniqueKeysWithValues: (doorArgNames[tool] ?? [:]).map { ($0.value, $0.key) }))
    }

    public static func doorSchema(_ tool: String, _ schema: JSONValue) -> JSONValue {
        guard case .object(var fields) = schema else { return schema }
        let names = doorArgNames[tool] ?? [:]
        if case .object(let properties)? = fields["properties"] {
            fields["properties"] = .object(doorArgs(tool, properties))
        }
        if case .array(let required)? = fields["required"] {
            fields["required"] = .array(required.map { value in
                guard case .string(let name) = value else { return value }
                return .string(names[name] ?? name)
            })
        }
        for key in ["allOf", "anyOf", "oneOf"] {
            if case .array(let forms)? = fields[key] {
                fields[key] = .array(forms.map { doorSchema(tool, $0) })
            }
        }
        if let excluded = fields["not"] { fields["not"] = doorSchema(tool, excluded) }
        return .object(fields)
    }

    private static func renamed(_ fields: [String: JSONValue], _ names: [String: String]) -> [String: JSONValue] {
        guard !names.isEmpty else { return fields }
        var result: [String: JSONValue] = [:]
        for key in fields.keys.sorted() {
            let name = names[key] ?? key
            if name != key, let existing = fields[name], names[name] == nil, existing != .null, existing != fields[key] {
                result[key] = fields[key]
            } else if fields[key] != .null || result[name] == nil { result[name] = fields[key] }
        }
        return result
    }

    public static let chromeVerbs = ["close_tab", "hand_over", "navigate", "snapshot", "look", "click", "fill", "type", "select",
                              "keypress", "set_checked", "double_click", "drag", "wait", "scroll", "media", "reload_extension"]

    public static func authoredAction(_ tool: String) -> String { "authored." + tool }

    public static func authoredTool(_ id: String) -> String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("authored."), trimmed.count > 9 else { return nil }
        return String(trimmed.dropFirst(9))
    }

    public static func appAction(_ tool: String) -> String? { foldedTools[tool] }

    public static func appAction(_ tool: String, input: [String: JSONValue]) -> String? {
        let tool = canonical(tool)
        if let id = appAction(tool) { return id }
        return AppActionBinding.actionID(tool: tool, input: input)
    }

    public static func isFoldedAction(_ id: String) -> Bool {
        AppActionBinding.declaredBinding(id)?.folded == true
    }

    public static func ranTool(_ name: String, input: [String: JSONValue]) -> String {
        ranCall(name, input: input).tool
    }

    public static func ranCall(_ name: String, input: [String: JSONValue]) -> (tool: String, input: [String: JSONValue]) {
        let input = doorCall(name, input)
        let args: [String: JSONValue] = if case .object(let args)? = input["args"] { args } else { [:] }
        if name == "app", case .string(let item)? = input["action"] ?? input["item"],
           item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(".say"),
           authoredTool(item) == nil {
            let page = (input["page"].flatMap { if case .string(let text) = $0 { text } else { nil } } ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if page.isEmpty || page == "home" { return ("agent_message", args) }
        }
        guard name == "app", case .string(let action)? = input["action"],
              let binding = AppActionBinding.declaredBinding(action), binding.folded else { return (name, input) }
        return (binding.tool, binding.arguments(args))
    }

    public static func ranInput(_ name: String, input: [String: JSONValue]) -> [String: JSONValue] {
        ranCall(name, input: input).input
    }

    public static func shown(_ name: String, input: JSONValue) -> (name: String, input: JSONValue) {
        guard name == "app", case .object(let given) = input, case .string(let raw)? = given["action"] else {
            return (name, input)
        }
        let fields = doorCall(name, given)
        let action = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !action.isEmpty else { return (name, input) }
        let ran = action == "ledger.list" ? "task_ledger_list" : (authoredTool(raw) ?? ranTool(name, input: fields))
        return (ran == name ? action : ran, fields["args"] ?? .object([:]))
    }

    public static func shown(_ name: String, inputJSON: String?) -> (name: String, inputJSON: String?) {
        guard name == "app", let inputJSON, let value = try? JSONValue.parse(Data(inputJSON.utf8)) else {
            return (name, inputJSON)
        }
        let call = shown(name, input: value)
        guard call.name != name else { return (name, inputJSON) }
        return (call.name, (try? call.input.serialize(pretty: false)) ?? inputJSON)
    }

    public static func appCall(_ name: String, input: [String: JSONValue]) -> [String: JSONValue]? {
        let args = input.filter { !$0.key.hasPrefix("__") }
        guard let id = appAction(name) else { return nil }
        return args.isEmpty ? ["action": .string(id)] : ["action": .string(id), "args": .object(doorArgs(name, args))]
    }

    public static func foldedToolHint(_ name: String, input: [String: JSONValue] = [:]) -> String {
        guard let call = appCall(name, input: input),
              let data = try? JSONValue.object(call).serializedData(pretty: false) else { return "Use app — {} is your home and every page." }
        return "Use app " + String(decoding: data, as: UTF8.self) + " — {} is your home and every page."
    }

    private static let proseByText = Mutex<[Data: String]>([:])

    public static func foldedProse(_ text: String) -> String {
        proseByText.withLock { proseByText in
            let key = Data(text.utf8)
            if let known = proseByText[key] { return known }
            let out = foldProse(text)
            if proseByText.count >= 4096 { proseByText.removeAll(keepingCapacity: true) }
            proseByText[key] = out
            return out
        }
    }

    private static func foldProse(_ text: String) -> String {
        guard let pattern = foldedNamePattern else { return text }
        var out = text
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: out), let id = appAction(String(out[range])) else { continue }
            out.replaceSubrange(range, with: id)
        }
        return out
    }

    static func isPointerKey(_ key: String) -> Bool {
        ["read_more", "next_call", "read_with", "read_context", "reply_with", "inspect_receipt", "read_locator",
         "parent_read", "next_read", "blocking_items", "read", "open_current_file"].contains(key)
            || key.hasSuffix("_invitation") || foldedTools[key] != nil
    }

    public static func appCallPointers(_ value: JSONValue) -> JSONValue {
        switch value {
        case .array(let items): return .array(items.map(appCallPointers))
        case .object(let fields):
            return .object(Dictionary(uniqueKeysWithValues: fields.map { key, value in
                (key, isPointerKey(key) ? appPointer(value) : appCallPointers(value))
            }))
        default: return value
        }
    }

    public static func appPointer(_ value: JSONValue) -> JSONValue {
        if case .array(let items) = value { return .array(items.map(appPointer)) }
        guard case .object(let fields) = value, case .string(let tool)? = fields["tool"],
              appAction(tool) != nil else { return value }
        let prose = fields.filter { foldedProseKeys.contains($0.key) }
        var args = fields.filter { $0.key != "tool" && prose[$0.key] == nil }
        for key in ["input", "arguments"] { if case .object(let given)? = args[key], args.count == 1 { args = given } }
        guard let call = appCall(tool, input: args) else { return value }
        return .object(prose.merging(["tool": .string("app"), "input": .object(call)]) { _, new in new })
    }

    public static let foldedProseKeys = ["detail", "message", "note", "hint", "instruction", "error", "reason", "fix",
                                         "content_note", "next_turn_note", "recovery_hint"]

    private static let foldedNamePattern = try? NSRegularExpression(
        pattern: "(?<![A-Za-z0-9_./])(" + foldedTools.keys.filter { $0.contains("_") || $0.contains(".") }
            .sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            + ")(?![A-Za-z0-9_])"
            + "|(?<=`)(" + foldedTools.keys.filter { !$0.contains("_") && !$0.contains(".") }
            .sorted().map(NSRegularExpression.escapedPattern).joined(separator: "|") + ")(?=`)")

    public static func canonical(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

public final class ShownToolNames: Sendable {
    private let pending = Mutex<[String: (name: String, step: String?, input: JSONValue?)]>([:])

    public init() {}

    public func use(_ name: String, input: JSONValue, id: String) -> (name: String, input: JSONValue, step: String?) {
        let call = ToolNameAliases.shown(name, input: input)
        let step = ToolNameAliases.stepWords(name, input: input)
        pending.withLock { $0[id] = (call.name, step, input) }
        return (call.name, call.input, step)
    }

    public func result(_ name: String, id: String) -> String { finish(name, id: id).name }

    public func finish(_ name: String, id: String) -> (name: String, step: String?, input: JSONValue?) {
        pending.withLock { $0.removeValue(forKey: id) } ?? (name: name, step: nil, input: nil)
    }
}
