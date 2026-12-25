import Foundation
import PersistenceCore
// Blueprint: | `AgentWorkspaceConversation.swift` | `AgentWorkspaceConversation` enum; `project` |

enum AgentWorkspaceConversation {
    static func project(input: [String: JSONValue], title: String, result: JSONValue) -> WorkspacePage {
        guard case .string(let agent)? = input["agent"], !agent.isEmpty else {
            return .init(title: title, content: result, items: [], actions: [])
        }
        var content: [String: JSONValue]
        if case .object(let row) = result { content = row }
        else { content = ["result": result] }
        let phase: String
        if case .string(let state)? = content["state"] { phase = state }
        else if case .string(let status)? = content["status"] { phase = status }
        else { phase = "unknown" }
        let exchanges = JSONValue.objectArray(content.removeValue(forKey: "exchanges"))
        let signIn = ([content] + exchanges).contains { $0["needs_authentication"] == .bool(true) }
        let waiting = ["sending", "waiting", "queued", "running", "working", "pending", "delivering", "accepted"].contains(phase)
        let needsAttention = ["attention", "failed", "unavailable", "outcome_unknown", "reconnect_required", "needs_setup", "blocked", "denied",
            "blocked_by_trust", "session_unavailable", "no_outbound_route"].contains(phase)
            || content["error"] != nil || signIn
        var latest = input
        latest.removeValue(forKey: "details")
        if latest.removeValue(forKey: "cursor") != nil { latest.removeValue(forKey: "limit") }
        let source = AgentWorkspaceLocation.record(tool: "agent_read", input: latest, title: title)
        if input["details"] == .bool(true) {
            return .init(title: title + " — Details", content: result, items: [], actions: [
                .init(label: "Back to conversation", action: .open(source))
            ])
        }
        var actions: [AgentWorkspaceButton] = [
            .init(label: waiting ? "Check for the reply" : "Refresh conversation", action: .open(source))
        ]
        var detail = latest
        detail["details"] = .bool(true)
        actions.append(.init(label: needsAttention ? "Inspect what needs attention" : "Conversation details",
            action: .open(.record(tool: "agent_read", input: detail, title: title))))
        if ["not_opened", "no_history", "unknown_contact"].contains(phase) { actions.removeAll() }
        func open(_ cursor: String, alone: Bool) -> AgentWorkspaceLocation {
            var read = latest
            read["cursor"] = .string(cursor)
            if alone { read["limit"] = .int(1) }
            return .record(tool: "agent_read", input: read, title: title)
        }
        if let next = content.removeValue(forKey: "next_cursor")?.nonblankString {
            actions.append(.init(label: "Earlier exchanges", action: .open(open(next, alone: false))))
        }
        if input["cursor"] != nil { actions.append(.init(label: "Recent exchanges", action: .open(source))) }
        let items = exchanges.map { exchange -> AgentWorkspaceItem in
            var row = exchange
            let whole: AgentWorkspaceLocation? = if let cursor = row.removeValue(forKey: "cursor")?.nonblankString {
                input["limit"] == .int(1) && input["cursor"] != nil ? nil : open(cursor, alone: true)
            } else if row["answer_clipped"] == .bool(true), let read = row["read_with"]?.objectValue, read["tool"] == .string("agent_read"),
                      let locator = read["input"]?.objectValue {
                .record(tool: "agent_read", input: locator, title: title)
            } else { nil }
            for key in ["conversation_id", "message_id", "task_id", "read_with", "reply_with", "release_with", "message_facts", "continuation"] {
                row.removeValue(forKey: key)
            }
            return .init(title: (exchange["asked_by"]?.stringValue ?? title) + " — " + (exchange["at"]?.stringValue ?? ""),
                         content: .object(row), actions: whole.map { [.init(label: "Read it whole", action: .open($0))] } ?? [])
        }
        let advanced = ["conversation_id", "message_id", "task_id"].contains { input[$0] != nil }
        let unknown = ["outcome_unknown", "session_unavailable"].contains(phase)
            || content["status"] == .string("outcome_unknown")
        if phase != "unknown_contact", !waiting && !unknown && content["can_reply"] != .bool(false) && (!advanced || agent.hasPrefix("bot:")) {
            let conversation: String?
            if case .string(let value)? = input["conversation"] { conversation = value }
            else { conversation = nil }
            actions.insert(.init(label: ["not_opened", "no_history"].contains(phase) ? "Start talking" : "Reply",
                action: .message(agent: agent, conversation: conversation, name: title), needsText: true), at: 0)
        }
        if waiting || needsAttention {
            content["workspace_recovery"] = .string(waiting
                ? "Waiting here; the answer returns through the saved connection. No resend needed."
                : "Your conversation is preserved. Check its saved result before sending anything again.")
        }
        if needsAttention && (signIn
            || ["reconnect_required", "needs_setup", "unavailable", "no_outbound_route"].contains(content["status"]?.stringValue ?? phase)) {
            actions.append(.init(label: "Check connections", action: .open(.area("connections"))))
        }
        content.removeValue(forKey: "reply_with")
        content.removeValue(forKey: "inspect_receipt")
        for key in ["agent", "agent_id", "can_reply", "conversation_id", "message_id", "task_id", "read_with", "clipped"] {
            content.removeValue(forKey: key)
        }
        return .init(title: title, content: .object(content), items: items, actions: actions)
    }
}
