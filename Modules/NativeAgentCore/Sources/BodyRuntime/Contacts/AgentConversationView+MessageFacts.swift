import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `AgentConversationView+MessageFacts.swift` | Read exact contact exchange and queue evidence without advancing either. |

extension AgentConversationView {
    static func readMessage(_ row: AgentConversationRecord?, id: String, agent: String, dataRoot: URL,
                            detail: String = "This exact exchange is unavailable in the retained conversation.") -> JSONValue {
        let held = heldFacts(id, agent: agent, dataRoot: dataRoot) ?? [:]
        guard let row else {
            guard !held.isEmpty else {
                return .object(["status": .string("unavailable"), "exchange": .string(id),
                    "message_facts": MessageFacts.project(id: id, accepted: nil), "detail": .string(detail)])
            }
            return .object(held.merging(["status": .string("read"), "agent_id": .string(agent), "execution": .string("executed"),
                "effect": .string("none")]) { _, read in read })
        }
        var fields: [String: JSONValue] = ["status": .string("read"), "agent_id": .string(row.agent),
            "conversation": .string(row.id), "execution": .string("executed"), "effect": .string("none")]
        fields.merge(held) { retained, _ in retained }
        if let exchange = row.exchanges?.first(where: { $0.id == id }) {
            fields["last_send_status"] = .string(exchange.status)
            fields["message_id"] = exchange.messageID.map(JSONValue.string)
            fields["conversation_id"] = exchange.protocolConversationID.map(JSONValue.string)
            fields["task_id"] = exchange.taskID.map(JSONValue.string)
            if let reply = exchange.reply {
                fields["reply"] = .string(reply)
                fields["reply_truncated"] = .bool(exchange.replyTruncated)
                if row.agent.hasPrefix("peer:") { fields["untrusted_remote_data"] = .bool(true) }
            }
        }
        addMessageFacts(to: &fields, row: row, id: id, dataRoot: dataRoot)
        return .object(fields)
    }

    static func addMessageFacts(to fields: inout [String: JSONValue], row: AgentConversationRecord,
                                id: String, dataRoot: URL) {
        let exchange = row.exchanges?.last(where: { $0.id == id })
        let queued = row.queued?.first(where: { $0.id == id })
        let accepted: JSONValue?
        if exchange != nil { accepted = MessageFacts.evidence("local_exchange", id) }
        else { accepted = queued.map { MessageFacts.evidence("local_queue", $0.id) } }

        let locator = MessageFacts.locator("agent.read", ["agent": .string(row.agent),
            "conversation": .string(row.id), "exchange": .string(id)])
        let deliveredAt = exchange.flatMap { AgentConversationDelivery.deliveredAt($0, in: row) }
        let reached = deliveredAt.map { _ in MessageFacts.evidence("recipient_tool_response", id) } ?? exchange?.recipientEvidence
        let answer = exchange.flatMap { replyEvidence($0, in: row, dataRoot: dataRoot) }
        let refusal = queued?.notSentReason != nil || (id == row.operationID && row.sendFailed && row.sendEvidence["sent"] == .bool(false))
        let refused = refusal ? MessageFacts.evidence("send_refusal", id, state: "failed") : nil
        fields["message_facts"] = MessageFacts.project(id: id, accepted: accepted,
            reached: reached ?? answer ?? refused, read: answer, readWith: locator)
        fields["read_with"] = fields["read_with"] ?? locator
        fields["exchange"] = .string(id)
        if let deliveredAt { fields["delivered_at"] = .string(deliveredAt) }
    }

    private static func replyEvidence(_ exchange: AgentConversationExchange, in row: AgentConversationRecord, dataRoot: URL) -> JSONValue? {
        if row.agent.hasPrefix("bot:"), exchange.status == "completed", exchange.reply != nil, let id = exchange.resultID {
            return MessageFacts.evidence("helper_shelf_answer", id.uuidString)
        }
        guard row.agent.hasPrefix("peer:") else { return nil }
        if exchange.id == row.operationID && AgentConversationSession.heldSend(row)
            || exchange.deliveredAt != nil || AgentConversationStore.retainsHeldDelivery(exchange.status) || exchange.status == "delivered" {
            let held = HeldSends(dataRoot: dataRoot).read(exchange.id)
            if let replyID = held.answerID(for: row.agent) {
                return MessageFacts.evidence("held_answer", replyID)
            }
        }
        if exchange.reply != nil, let replyID = exchange.replyEvidenceID { return MessageFacts.evidence("attributed_contact_answer", replyID) }
        let sent = [exchange.id, exchange.messageID].compactMap { $0 }
        let answer = (try? ContactThread.lines(dataRoot: dataRoot, owner: String(row.agent.dropFirst(5)), tailBytes: 262_144))?
            .last { line in !line.mine && line.answers.map(sent.contains) == true }
        return answer.map { MessageFacts.evidence("attributed_contact_answer", $0.id) }
    }
}
