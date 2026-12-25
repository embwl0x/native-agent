import Foundation
import PersistenceCore
// Blueprint: | `AgentWorkspaceMessages.swift` | Messages thread projections and existing app compose action |

enum AgentWorkspaceMessages {
    static func rowNote(_ row: [String: JSONValue]) -> String? {
        if row["text_status"] == .string("retracted") { return "Message withdrawn" }
        if row["text_status"] == .string("edited_empty") { return "Changed · Messages marks the current record empty" }
        if row["text_status"] == .string("change_unavailable") { return "Messages change details unreadable" }
        var notes = [text(row["reaction_label"])].compactMap { $0 }
        if let reaction = row["reaction"]?.objectValue, let target = text(reaction["target_guid"]) {
            let part = text(reaction["target_part"]).map { " (part " + $0 + ")" } ?? ""
            notes.append("Target " + target + part)
        }
        if let origin = text(row["thread_originator_guid"]) { notes.append("Reply to " + origin) }
        if row["change_status"] == .string("parts_retracted") { notes.append("Part of this message was withdrawn") }
        else if text(row["date_edited"]) != nil { notes.append("Edited") }
        let files = JSONValue.objectArray(row["attachments"])
        notes += files.map { text($0["filename"]) ?? text($0["mime_type"]) ?? text($0["uti"]) ?? "Attachment" }
        if row["attachments_truncated"] == .bool(true) { notes.append("More attachments") }
        switch text(row["text_status"]) {
        case "archived_text_not_decoded":
            notes.append(row["text_unavailable_reason"] == .string("archive_exceeds_64kib_budget")
                ? "The archived text exceeds the 64 KiB read limit. Open Messages to read the original."
                : "This reader cannot decode the archived text. Open Messages to read the original.")
        case "attachment_only" where !files.isEmpty, "no_plain_text" where !files.isEmpty:
            break
        case "attachment_only":
            notes.append("Attachment")
        case "no_plain_text":
            if row["has_attachments"] == .bool(true) { notes.append("Attachment indicated. No plain text is available.") }
            else if notes.isEmpty { notes.append("No plain text is available for this record.") }
        default:
            if row["text_truncated"] == .bool(true), text(row["text"]) == nil { notes.append("No text visible in this excerpt.") }
        }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    static func replyAction(_ row: [String: JSONValue], requested: String?, title: String) -> AgentWorkspaceAction? {
        guard let id = text(row["thread_id"]), requested == id, case .array(let participants)? = row["participants"] else { return nil }
        let handles = participants.compactMap { $0.objectValue.flatMap { text($0["handle"]) } }
        guard !handles.isEmpty, handles.count == participants.count, Set(handles).count == handles.count else { return nil }
        return .perform(tool: "messages.send", input: ["thread_id": .object(["thread_id": .string(id),
            "participants": .array(handles.map { .object(["handle": .string($0)]) })])],
            title: "Reply to \(title)", textField: "body", isEffect: true)
    }

    static func project(input: [String: JSONValue], result: JSONValue) -> WorkspacePage {
        let compose = AgentWorkspaceButton(label: "Compose message", action: .open(.record(tool: "app", input: ["find": .string("messages.send"), "args": .object([:])], title: "Compose message")))
        let openApp = AgentWorkspaceButton(label: "Open Messages view", action: .perform(tool: "go", input: ["name": .string("Messages")],
            title: "Messages view", textField: nil, isEffect: true))
        let rowsKey = input["from_me"] == nil ? "threads" : "messages"
        guard case .object(var content) = result, content["status"] == .string("completed"),
              case .array(let rows)? = content[rowsKey] else {
            var failure: [String: JSONValue]
            if case .object(let value) = result { failure = value } else { failure = ["result": result] }
            failure["history_note"] = .string(
                "The conversation reader is unavailable. Open Messages view remains available; it does not itself select a particular thread.")
            return .init(title: "Messages", content: .object(failure), items: [], actions: [openApp, compose])
        }
        content.removeValue(forKey: rowsKey)
        let requested = text(input["thread_id"])
        var items = rows.map { value -> AgentWorkspaceItem in
            guard case .object(var row) = value else { return .init(title: "Conversation", content: value, actions: []) }
            if rowsKey == "messages", let note = rowNote(row) { row["display_note"] = .string(note) }
            let participants = row["participants"]?.arrayValue?.compactMap(\.objectValue) ?? []
            let people = participants.compactMap { text($0["name"]) ?? text($0["handle"]) }
            let title = text(row["name"]) ?? (people.isEmpty ? "Conversation" : people.joined(separator: ", "))
            var actions: [AgentWorkspaceButton] = []
            if let id = text(row["thread_id"]), requested == nil || requested == id {
                let location = AgentWorkspaceLocation.record(tool: "messages.recent", input: ["thread_id": .string(id)], title: title)
                if requested == nil {
                    actions.append(.init(label: "Open conversation", action: .open(location)))
                } else if let reply = replyAction(row, requested: requested, title: title) {
                    actions.append(.init(label: "Reply to this conversation", action: reply, needsText: true))
                }
            }
            actions.append(openApp)
            return .init(title: String(title.prefix(160)), content: .object(row), actions: actions)
        }
        let conversationTitle = requested != nil && items.count == 1 ? items[0].title : "Messages"
        if requested != nil, case .array(let messages)? = content.removeValue(forKey: "messages") {
            for value in messages {
                guard case .object(var message) = value else { continue }
                let sender = message["from_me"] == .bool(true) ? "You" : (text(message["sender"]) ?? "Participant")
                if let note = rowNote(message) { message["display_note"] = .string(note) }
                let title = text(message["date"]).map { "\(sender) · \($0)" } ?? sender
                items.append(.init(title: String(title.prefix(200)), content: .object(message), actions: []))
            }
        }
        content["conversation_note"] = .string(requested == nil
            ? "Open a conversation to read recent messages. Each conversation keeps its exact identity."
            : """
                This window keeps the exact conversation and its participants. Unavailable message formats are labeled explicitly. Replies recheck \
                participants before sending.
                """)
        if input["from_me"] != nil { content["conversation_note"] = content["history_ordering"] }
        var actions = [openApp, compose]
        if requested == nil {
            if case .int(let next)? = content["next_offset"] {
                actions.insert(.init(label: "More conversations", action: .open(.record(tool: "messages.recent", input: input.merging(["offset": .int(
                    next)]) { _, new in new }, title: "Messages"))), at: 0)
            }
            actions.append(.init(label: "Find messages", action: .perform(tool: "messages.recent", input: [:], title: "Find messages",
                textField: "query", isEffect: false), needsText: true))
        }
        if let requested {
            if case .int(let cursor)? = content.removeValue(forKey: "older_before_message_id"), cursor > 0 {
                actions.append(.init(label: "Older messages", action: .open(.record(tool: "messages.recent", input: ["thread_id": .string(requested),
                    "before_message_id": .int(cursor)], title: conversationTitle))))
            }
            if input["before_message_id"] != nil {
                actions.append(.init(label: "Recent messages", action: .open(.record(tool: "messages.recent", input: ["thread_id": .string(requested)],
                    title: conversationTitle))))
            }
            actions.append(.init(label: "All Messages conversations", action: .open(.record(tool: "messages.recent", input: ["limit": .int(16)],
                title: "Messages"))))
        }
        return .init(title: conversationTitle, content: .object(content), items: items, actions: actions)
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard case .string(let text)? = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text != "missing value" else { return nil }
        return text
    }
}
