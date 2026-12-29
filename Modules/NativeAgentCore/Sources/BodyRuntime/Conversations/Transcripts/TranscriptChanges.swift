import Foundation
import DeskCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TranscriptChanges.swift` | `TranscriptChanges`: what a saved step left changed, read from its own receipt and named by the thing the action works on: a file, a Desk item, a setting's old and new value and the page that draws its row, a message, a memory, an ability; a read, a preview, a change to nothing and an act that names no such thing leave none; a refused or failed act stands as left undone; one an undo ended says how, from its own row (`UndoEnding`) |

public enum TranscriptChanges {
    private struct Act {
        let id: String
        let args: [String: JSONValue]
        let answer: [String: JSONValue]
        var landed: Landing
        var receipt: String?

        var group: String { String(id.prefix { $0 != "." }) }
        var verb: String { String(id.drop { $0 != "." }.dropFirst()) }

        func text(_ keys: String...) -> String? {
            for fields in [answer, args] {
                for key in keys { if let text = fields[key]?.trimmedString { return text } }
            }
            return nil
        }

        func given(_ keys: String...) -> String? {
            for key in keys { if let text = args[key]?.trimmedString { return text } }
            return nil
        }
    }

    private typealias Landing = ReceiptSteps.Step.Landing

    private struct Thing {
        var about: String
        var title: String
        var link: String?
        var said: String?
        var was: String?
    }

    public static func read(_ metadata: ChatMessageMetadata?, sendWord: (String) -> String? = { _ in nil }, deskTitle: (String) -> String?) -> [TranscriptChange] {
        guard let metadata, metadata.kind != InlineInteractionWire.transcriptKind, let name = metadata.toolName else { return [] }
        let given = parsed(metadata.inputJSON), result = parsed(metadata.resultSummary)
        var pictures = (metadata.shown ?? []).enumerated().filter { !$0.element.id.hasPrefix("seen-") }
        func tile(_ path: String) -> Int? {
            pictures.firstIndex { $0.element.path == path }.map { pictures.remove(at: $0).offset }
        }
        let held = metadata.undoSteps ?? []
        var actions = acts(name, given: given, result: result, ops: metadata.receiptActs ?? [])
        for step in held {
            var fields: [String: JSONValue] = [:]
            if step.trashed {
                fields["path"] = .string(step.before)
                fields["ref"] = .string(step.subject)
                fields["name"] = step.name.map(JSONValue.string)
                fields["version_count"] = step.versions.map { .int(Int64($0)) }
            } else if step.action == "setting.set" {
                fields["setting"] = .string(step.subject)
                let original = try? step.settingEvidence()
                fields["old_value"] = original?.value
                for key in ["saved_before", "saved_after", "chat_access_before", "chat_access_after"] {
                    fields[key] = original?.policy?[key]
                }
                fields["new_value"] = try? JSONValue.parse(Data(step.after.utf8))
            } else if step.action == "agent.recipe_write" { fields["host"] = .string(step.subject) }
            let index = actions.firstIndex { $0.receipt == step.id && $0.id == step.action }
            if let index {
                let act = actions[index]
                actions[index] = Act(id: act.id, args: act.args, answer: act.answer.merging(fields) { _, held in held },
                                     landed: act.landed, receipt: act.receipt)
            } else {
                actions.append(Act(id: step.action, args: [:], answer: fields, landed: .landed(nil), receipt: step.id))
            }
        }
        var changes = actions.flatMap { act in
            change(act, sendWord: sendWord, deskTitle: deskTitle, tile: tile)
        }
        if ToolNameAliases.shown(name, input: .object(given)).name == "image_generate" || result["action"] == .string("image.generate") {
            changes += pictures.map { index, picture in
                TranscriptChange(about: "file:" + (picture.path ?? picture.id), act: "image.generate", title: picture.name ?? "Picture", said: "Made",
                                 link: picture.path.map { "file:" + $0 }, tile: index)
            }
        }
        return changes.map { change in
            guard let ending = change.receipt.flatMap({ metadata.undone?[$0] }) else { return change }
            var change = change
            change.said = ending.said
            if ending.outcome != .unknown, let path = ending.destination {
                let name = (path as NSString).lastPathComponent
                change.link = change.act == "make.remove" ? "page:desk/made:" + name : "file:" + path
                if let step = held.first(where: { $0.id == change.receipt }), step.before != path {
                    change.said += " as " + line(name, limit: 121)
                }
            }
            return change
        }
    }

    private static func parsed(_ json: String?) -> [String: JSONValue] {
        json.flatMap { try? JSONValue.parse(Data($0.utf8)) }?.objectValue ?? [:]
    }

    private static func acts(_ name: String, given: [String: JSONValue], result: [String: JSONValue], ops: [ReceiptAct]) -> [Act] {
        let batch = given["actions"] != nil || result["receipts"] != nil
        if batch || given["script"] != nil || result["calls"] != nil || !ops.isEmpty {
            let call = batch ? "app actions" : "app script"
            let steps = ReceiptSteps(call: call, input: given, result: result, saved: ["ops": .array(ops.map(\.operation))])
            return steps?.rows.compactMap(act) ?? []
        }
        guard !result.isEmpty else { return [] }
        let call = ToolNameAliases.shown(name, input: .object(given)), args = call.input.objectValue ?? [:]
        let id = ToolNameAliases.appAction(call.name, input: args) ?? call.name
        return [ReceiptSteps.Step(id, args: args, fields: result)].compactMap(act)
    }

    private static func act(_ step: ReceiptSteps.Step) -> Act? {
        let fields = step.fields
        guard let landing = step.landing else { return nil }
        var answer = fields.merging(fields["result"]?.objectValue ?? [:]) { own, _ in own }
        answer.merge(step.ids) { own, _ in own }
        return Act(id: step.call, args: step.args, answer: answer, landed: landing, receipt: step.receipt)
    }

    private static func change(_ act: Act, sendWord: (String) -> String?, deskTitle: (String) -> String?, tile: (String) -> Int?) -> [TranscriptChange] {
        guard let done = participles[act.verb.isEmpty ? act.id : act.verb] ?? participles[act.verb.prefix { $0 != "_" }.description],
              let thing = place(of: act, sendWord: sendWord, deskTitle: deskTitle) else { return [] }
        let title = line(thing.title, limit: 121)
        if let key = act.answer["message_facts"]?.objectValue?["id"]?.nonblankString,
           let now = sendWord(key), ["agent.job", "agent.message", "claude.send", "codex.queue", "chat.reply"].contains(act.id) {
            return [TranscriptChange(about: thing.about, act: act.id, title: title, said: now, link: thing.link, receipt: act.receipt)]
        }
        switch act.landed {
        case .skipped(let n):
            let said = n.map { "I didn't start step \($0)." } ?? "I didn't start this."
            return [TranscriptChange(about: thing.about, act: act.id, title: title, said: said, left: true)]
        case .landed(let issue):
            let path = thing.link.flatMap { $0.hasPrefix("file:") ? String($0.dropFirst(5)) : nil }
            var said = thing.said ?? issue.map { "I made a change. " + line($0, limit: 181) } ?? done
            if ["files.trash", "make.remove"].contains(act.id), let reason = act.text("undo_unavailable") { said += " · " + reason }
            return [TranscriptChange(about: thing.about, act: act.id, title: title, said: said, link: thing.link,
                                     tile: path.flatMap(tile), receipt: act.receipt, was: thing.was)]
        case .unsure(let why):
            return [TranscriptChange(about: thing.about, act: act.id, title: title,
                                     said: "I couldn't confirm this: " + done.lowercased() + (why.map { ". " + line($0, limit: 181) } ?? ""),
                                     link: thing.link, left: true)]
        case .failed(let why):
            let about = act.answer["argument_path"] == nil ? thing.about : act.id
            return [TranscriptChange(about: about, act: act.id, title: title,
                                     said: "Not " + done.lowercased() + (why.map { ": " + line($0, limit: 181) } ?? ""),
                                     link: act.group == "files" ? nil : thing.link, left: true)]
        }
    }

    private static func place(of act: Act, sendWord: (String) -> String?, deskTitle: (String) -> String?) -> Thing? {
        switch act.group {
        case "make" where act.id == "make.remove":
            guard let ref = act.text("ref") else { return nil }
            let count = act.answer["version_count"]?.exactIntegerValue
            let versions = count.map { " · \($0) version" + ($0 == 1 ? "" : "s") } ?? ""
            return Thing(about: "make:" + ref, title: act.text("name") ?? ref, said: "Moved to Trash" + versions)
        case "files", "mail", "mac":
            guard ["files.write", "files.copy", "files.move", "files.trash", "files.patch", "mail.save_attachment", "mac.screenshot_save"].contains(act.id),
                  let path = act.text("destination", "path", "to") else { return nil }
            let full = NSString(string: path).expandingTildeInPath
            return Thing(about: "file:" + full, title: (full as NSString).lastPathComponent,
                         link: act.id == "files.trash" || !full.hasPrefix("/") ? nil : "file:" + full)
        case "desk", "queue":
            let handle = act.text("handle"), named = handle.flatMap(deskTitle) ?? act.text("title") ?? act.given("text")
            guard handle != nil || named != nil else { return nil }
            return Thing(about: "desk:" + (handle ?? act.id), title: named ?? "A Desk item", link: handle.map { "page:desk/" + $0 })
        case "setting":
            guard let setting = act.text("setting") else { return nil }
            let page = act.answer["shown_on"]?.trimmedString ?? act.answer["page"]?.trimmedString ?? "settings"
            let was = value(act.answer["old_value"]), new = value(act.answer["new_value"])
            var thing = Thing(about: TranscriptChange.settingMark + setting, title: act.text("label") ?? setting, link: "page:" + page)
            if was == new, act.answer["saved_before"] != act.answer["saved_after"] {
                thing.said = "Saved policy changed"
            } else if was == new, let before = value(act.answer["chat_access_before"]),
                      let after = value(act.answer["chat_access_after"]), before != after {
                thing.said = "Chat file access: \(before) → \(after)"
            } else {
                thing.said = new.map { new in was.map { $0 + " → " + new } ?? new }
                thing.was = was
            }
            return thing
        case "layout":
            return Thing(about: "layout", title: "How the app is laid out", link: nil)
        case "agent" where act.id == "agent.recipe_write":
            guard let host = act.text("host") else { return nil }
            return Thing(about: "recipe:" + host, title: "How I reach " + host, link: nil)
        case "agent" where act.id == "agent.job":
            guard let who = act.text("agent") else { return nil }
            let job = act.text("job", "id")
            return Thing(about: "job:" + (job ?? who), title: "A job for " + who, link: job.map { "page:desk/execution:" + $0 },
                         said: AgentMessageStanding.savedWord(act.answer))
        case "agent", "claude", "codex", "chat":
            guard ["message", "send", "reply", "queue"].contains(act.verb), let who = act.text("agent_name", "agent", "name", "title", "agent_id") else { return nil }
            let exchange = act.answer["message_facts"]?.objectValue?["id"]?.stringValue ?? act.text("exchange", "queued_id")
            let said = exchange.flatMap(sendWord) ?? AgentMessageStanding.savedWord(act.answer)
            return Thing(about: "message:" + (exchange ?? who.lowercased()), title: "Message to " + (who.hasPrefix("peer:") ? "another agent" : who),
                         link: act.answer["agent_id"]?.trimmedString.map { "page:home/agent/" + $0 }, said: said)
        case "memory", "memories":
            let id = act.text("id")
            guard id != nil || act.given("text") != nil else { return nil }
            let gone = act.verb == "forget"
            return Thing(about: "memory:" + (id ?? act.id), title: act.given("text") ?? "A memory",
                         link: gone ? nil : id.map { MemoriesFaceTarget.memory($0).link })
        case "ability":
            guard let id = act.text("id", "name") else { return nil }
            return Thing(about: "ability:" + id, title: act.text("name") ?? id, link: "page:capabilities")
        case "persona":
            return Thing(about: "persona:" + (act.given("title") ?? act.id), title: act.given("title") ?? "Who I am", link: "page:personality/documents")
        case "table", "make", "calendar", "reminders", "contacts", "bot", "schedule", "connector", "provider", "sense", "skill":
            guard let title = act.text("title", "name", "label", "summary") else { return nil }
            return Thing(about: act.group + ":" + (act.text("id", "ref") ?? title), title: title, link: act.answer["page"]?.trimmedString.map { "page:" + $0 })
        default: return nil
        }
    }

    private static func value(_ value: JSONValue?) -> String? {
        switch value {
        case .bool(let on)?: on ? "On" : "Off"
        case .string?, .int?, .double?: value?.scalarText.flatMap { $0.isEmpty ? nil : line($0, limit: 61) }
        default: nil
        }
    }

    private static func line(_ text: String, limit: Int) -> String {
        TextClipping.ellipsized(NativeAppSecretRedactor.redactText(text).split(whereSeparator: \.isWhitespace).joined(separator: " "), limit)
    }

    private static let participles: [String: String] = [
        "accept": "Accepted", "add": "Added", "add_ref": "Noted", "append": "Written", "apply": "Applied", "archive": "Archived", "blocked_on": "Waiting",
        "cancel": "Canceled",
        "close": "Closed", "commit": "Kept", "complete": "Done", "copy": "Copied", "create": "Made", "defer": "Put off", "delete": "Removed",
        "disable": "Turned off", "discard": "Discarded", "done": "Done", "drop": "Let go", "enable": "Turned on", "forget": "Forgotten",
        "job": "Started", "keep": "Turned on", "list_create": "Made", "list_rename": "Renamed", "make": "Made", "message": "Sent", "modify": "Changed",
        "move": "Moved", "note": "Noted", "off": "Turned off", "patch": "Changed", "pause": "Paused", "pin": "Pinned", "put": "Saved",
        "queue": "Sent", "recipe_write": "Changed", "remind": "Reminder set", "remove": "Removed", "rename": "Renamed", "reply": "Sent",
        "restore": "Brought back", "resume": "Turned on", "rewrite": "Changed", "save": "Saved", "screenshot_save": "Saved", "send": "Sent",
        "set": "Changed", "trash": "Moved to Trash", "update": "Changed", "veto": "Let go", "wait": "Waiting", "work_log": "Noted",
        "write": "Written",
    ]
}
