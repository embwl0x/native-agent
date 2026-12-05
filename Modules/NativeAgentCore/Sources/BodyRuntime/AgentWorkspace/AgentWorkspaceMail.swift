import Foundation
import NativeAgentCore
import MacNerves
import PersistenceCore
// Blueprint: | `AgentWorkspaceMail.swift` | Read checked Mail coverage and bind workspace actions |

enum AgentWorkspaceMail {
    static func itemActions(input: [String: JSONValue], title: String) -> [String: AgentWorkspaceAction] {
        var bound = input.filter { MailReadLocator.fields.contains($0.key) }
        bound["scope"] = input["scope"] ?? input["mailbox"] ?? .string("inbox")
        guard bound["message_id"] != nil, case .string(let id)? = bound["expected_message_id"], !id.isEmpty else { return [:] }
        var actions: [String: AgentWorkspaceAction] = [:]
        if bound["scope"] == .string("inbox") {
            actions["delete"] = .perform(tool: "mail.delete", input: bound, title: "Delete " + title, textField: nil, isEffect: true)
            actions["draft"] = .perform(tool: "mail.draft", input: bound, title: "Draft: " + title, textField: "body", isEffect: true)
            actions["reply"] = .perform(tool: "mail.reply", input: bound, title: "Reply: " + title, textField: "body", isEffect: true)
            actions["reply-all"] = .perform(tool: "mail.reply", input: bound.merging(["reply_all": .bool(true)]) { _, new in new }, title: "Reply all: "
                + title, textField: "body", isEffect: true)
            actions["archive"] = .perform(tool: "mail.archive", input: bound, title: "Archive " + title, textField: nil, isEffect: true)
            actions["mark-read"] = .perform(tool: "mail.mark_read", input: bound, title: "Mark read: " + title, textField: nil, isEffect: true)
        }
        return actions
    }

    static func project(input: [String: JSONValue], result: JSONValue) -> WorkspacePage {
        let open = AgentWorkspaceButton(label: "Open Mail view", action: .perform(tool: "go", input: ["name": .string("Mail")], title: "Mail view",
            textField: nil, isEffect: true))
        var actions: [AgentWorkspaceButton] = [open,
            .init(label: "Find email", action: .open(.record(tool: "app", input: ["find": .string("mail.search"), "args": .object([:])], title: "Find email"))),
            .init(label: "Compose email", action: .open(.record(tool: "app", input: ["find": .string("mail.send"), "args": .object([:])], title: "Compose email")))]
        guard case .object(var content) = result, case .array(let rows)? = content["messages"] else {
            return .init(title: "Mail", content: result, items: [], actions: actions)
        }
        let reply = ToolResult(result)
        let readable = reply.hasReadEvidence()
        if input["message_id"] == nil, readable,
           let offset = content["next_offset"] {
            var next = input
            next["offset"] = offset
            let tool = ["query", "from", "since", "category", "attachment"].contains(where: { input[$0] != nil }) ? "mail.search" : "mail.recent"
            actions.insert(.init(label: "More email", action: .open(.record(tool: tool, input: next, title: "Mail"))), at: 0)
        }
        if input["message_id"] == nil, input["query"] == nil, content["scope"] == .string("inbox"), input["all_categories"] != .bool(true) {
            actions.append(.init(label: "All categories", action: .open(.record(tool: "mail.recent", input: ["all_categories": .bool(true)],
                title: "Mail"))))
        }
        content.removeValue(forKey: "messages")
        content["preview_note"] = .string("""
            Open a message to read its body. A moved, changed, or ambiguous message is refused; refresh the same mailbox to locate it again. Replies \
            require an inbox message.
            """)
        return .init(title: "Mail", content: .object(content), items: rows.map { row in
            var title = "Email preview"
            if case .object(let object) = row, case .string(let subject)? = object["subject"], !subject.isEmpty { title = subject }
            var rowActions: [AgentWorkspaceButton] = []
            if case .object(let object) = row,
               let locator = MailReadLocator.parse(object, allowMissingMessageID: true),
               readable {
                var bound: [String: JSONValue] = ["message_id": .int(locator.id), "expected_message_id": .string(locator.messageID)]
                bound["scope"] = object["scope"] ?? content["scope"] ?? .string("inbox")
                if let account = locator.account { bound["expected_account"] = .string(account) }
                if let accountID = locator.accountID { bound["expected_account_id"] = .string(accountID) }
                if let position = locator.position { bound["position"] = .int(Int64(position)) }
                if input["message_id"] == .int(locator.id), input["expected_message_id"] == .string(locator.messageID), content["detail"] == .bool(true) {
                    if object["truncated"] == .bool(true), case .int(let end)? = object["body_end"], end > 0, end <= 2_000_000 {
                        rowActions.append(.init(label: "Read next part", action: .open(.record(tool: "mail.recent", input: bound.merging(["body_offset"
                            : .int(end)]) { _, new in new }, title: title))))
                    }
                    let actions = itemActions(input: bound, title: title)
                    if let reply = actions["reply"], case .perform(let tool, let input, let title, _, _)? = actions["reply-all"] {
                        rowActions.append(.init(label: "Reply to sender", action: reply, needsText: true))
                        rowActions.append(.init(label: "Reply to all", action: .open(.record(tool: "app", input: ["find": .string(tool), "args": .object(input)], title: title))))
                    }
                } else if input["message_id"] == nil {
                    rowActions.append(.init(label: "Read message", action: .open(.record(tool: "mail.recent", input: bound, title: title))))
                }
            }
            rowActions.append(open)
            return .init(title: title, content: row, actions: rowActions)
        }, actions: actions)
    }
}
