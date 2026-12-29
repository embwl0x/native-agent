import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentConversationView+MessageFacts.swift` | Read exact exchange, queued and held delivery evidence independently of answer state |

extension AgentConversationView {
    static func sent(_ row: AgentConversationRecord, id: String, dataRoot: URL) -> JSONValue {
        var fields: [String: JSONValue] = ["status": .string("read"), "agent_id": .string(row.agent), "conversation": .string(row.id)]
        addMessageFacts(to: &fields, row: row, id: id, dataRoot: dataRoot)
        return .object(fields)
    }

    static func addMessageFacts(to fields: inout [String: JSONValue], row: AgentConversationRecord,
                                id: String, dataRoot: URL, held: HeldSend? = nil, standing: AgentMessageStanding? = nil, readWith: JSONValue? = nil) {
        let exchange = row.exchanges?.last(where: { $0.id == id })
        let queued = row.queued?.first(where: { $0.id == id })
        let tracked = held.flatMap { $0.id == id && $0.sent?.row == row.id && $0.sent?.contact == row.agent ? $0 : nil }
        let accepted: JSONValue?
        if exchange != nil { accepted = MessageFacts.evidence("local_exchange", id) }
        else if tracked != nil { accepted = MessageFacts.evidence("local_held_send", id) }
        else { accepted = queued.map { MessageFacts.evidence("local_queue", $0.id) } }

        let locator = readWith ?? MessageFacts.locator("agent.read", ["agent": .string(row.agent),
            "conversation": .string(row.id), "exchange": .string(id)])
        let deliveredAt = row.reachedAt(id).map(NativeTimestampFormat.fractionalZulu)
        let answer = tracked?.answerID(for: row.agent).map { MessageFacts.evidence("held_answer", $0) }
            ?? exchange.flatMap { replyEvidence($0, in: row, dataRoot: dataRoot, held: held) }
        let word: AgentMessageStanding?
        if let standing { word = standing }
        else if let exchange { word = AgentMessageStanding.of(exchange, in: row, contact: row.name, answered: answer != nil) }
        else { word = AgentContactFlight(row, live: nil)?.queued.first { $0.id == id }?.standing(contact: row.name) }
        let recipient = exchange.flatMap { $0.reachedRecipient ? $0.recipientEvidence : nil }
        let heard = word?.heard == true || (tracked != nil && row.acceptedHeldSend(id))
        let reached = recipient ?? answer ?? (heard ? MessageFacts.evidence("recipient_acknowledgment", id) : nil)
        let refusal = queued?.notSentReason != nil || (id == row.operationID && row.sendFailed && row.sendEvidence["sent"] == .bool(false))
        let refused = refusal ? MessageFacts.evidence("send_refusal", id, state: "failed") : nil
        var facts = JSONValue.objectOrEmpty(MessageFacts.project(id: id, accepted: accepted,
            reached: reached ?? refused, read: answer, readWith: locator))
        facts["standing"] = word.map { .string($0.word) }
        facts["delivered_at"] = (deliveredAt ?? word?.arrivedAt.map(NativeTimestampFormat.fractionalZulu)).map(JSONValue.string)
        if recipient == nil { facts["departure"] = exchange?.recipientEvidence }
        fields["message_facts"] = .object(facts)
        fields["read_with"] = fields["read_with"] ?? locator
        fields["exchange"] = .string(id)
        if let at = facts["delivered_at"] { fields["delivered_at"] = at }
    }

    private static func replyEvidence(_ exchange: AgentConversationExchange, in row: AgentConversationRecord, dataRoot: URL,
                                      held: HeldSend?) -> JSONValue? {
        if row.agent.hasPrefix("bot:"), exchange.status == "completed", exchange.replied, let id = exchange.resultID {
            return MessageFacts.evidence("helper_shelf_answer", id.uuidString)
        }
        if exchange.peerRefused == true || row.operationID == exchange.id && row.peerRefused { return nil }
        if exchange.replied {
            return MessageFacts.evidence("attributed_contact_answer", exchange.replyEvidenceID ?? exchange.id)
        }
        guard row.agent.hasPrefix("peer:") else { return nil }
        if let replyID = exchange.heldAnswerID(in: row, root: dataRoot, held: held) {
            return MessageFacts.evidence("held_answer", replyID)
        }
        let sent = [exchange.id, exchange.messageID].compactMap { $0 }
        let answer = (try? ContactThread.lines(dataRoot: dataRoot, owner: String(row.agent.dropFirst(5)), tailBytes: 262_144))?
            .last { line in !line.mine && line.answers.map(sent.contains) == true }
        return answer.map { MessageFacts.evidence("attributed_contact_answer", $0.id) }
    }
}
