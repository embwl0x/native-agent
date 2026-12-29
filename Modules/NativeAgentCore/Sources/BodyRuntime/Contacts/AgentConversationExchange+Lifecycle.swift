import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AgentConversationExchange+Lifecycle.swift` | `AgentConversationExchange`: `started`, `absorb`, `timing` |

extension AgentConversationExchange {
    static func started(operationID: String, at date: Date, message: String?, byPerson: Bool = false) -> Self {
        .init(id: operationID, sentAt: date, prompt: message, promptTruncated: false, replyTruncated: false,
              phase: "sending", status: "outcome_unknown", byPerson: byPerson ? true : nil)
    }

    mutating func absorb(_ row: AgentConversationRecord) {
        guard row.phase != "sending", row.operationID == id else { return }
        let hadReply = replied
        let value = row.sendEvidence
        let observing = value["reply_observation"] == .string("running")
        let unknown = value["status"] == .string("outcome_unknown") && value["terminal"] == .bool(false)
        defer {
            if !observing, !unknown, row.phase != "waiting", settledAt == nil || (!hadReply && replied) {
                settledAt = Self.repliedAt(row.receipt, after: sentAt, key: replied ? "replied_at" : "ended_at") ?? Date()
            }
        }
        phase = Self.state(row.phase)
        if let conversation = row.readInput?["conversation_id"]?.nonblankString { protocolConversationID = conversation }
        if let task = row.readInput?["task_id"]?.nonblankString { taskID = task }
        if let reached = value["recipient_evidence"], !reachedRecipient || Self.reachedRecipient(reached.objectValue) {
            recipientEvidence = reached
        }
        resultID = value["entry_id"]?.nonblankString.flatMap(UUID.init(uuidString:))
        status = Self.state(row.sendStatus)
        if let card = value["approvalId"]?.nonblankString { approvalId = card }
        let answer = row.sendFailed && !row.peerRefused ? (text: nil as String?, truncated: false) : Self.answer(value)
        take(reply: answer.text, truncated: answer.truncated)
        replyEvidenceID = !replied ? nil : value["reply_evidence_id"]?.nonblankString
        partialReply = value["partial_reply"]?.nonblankString
        keepStanding(row)
    }

    static func answer(_ value: [String: JSONValue]) -> (text: String?, truncated: Bool) {
        let more = value["remote_evidence"]?.objectValue?["has_more"] == .bool(true)
        return (AgentConversationView.reply(value), more || value["reply_truncated"] == .bool(true))
    }

    var timing: [String: JSONValue] {
        var fields: [String: JSONValue] = ["sent_at": .string(NativeTimestampFormat.fractionalZulu(sentAt))]
        if let firstActivityAt { fields["first_activity_at"] = .string(NativeTimestampFormat.fractionalZulu(firstActivityAt)) }
        if let settledAt {
            fields[replied ? "replied_at" : "ended_at"] = .string(NativeTimestampFormat.fractionalZulu(settledAt))
            if let elapsed = Int64(exactly: (max(0, settledAt.timeIntervalSince(sentAt)) * 1000).rounded(.towardZero)) {
                fields["elapsed_ms"] = .int(elapsed)
            } else {
                fields["timing_error"] = .string("Conversation interval is not representable; preserve and repair its saved dates.")
            }
        }
        return fields
    }

    static func clipped(_ text: String, limit: Int) -> (text: String, truncated: Bool) {
        guard text.utf8.count > limit else { return (text, false) }
        var bytes = Data(text.utf8.prefix(limit))
        while !bytes.isEmpty {
            if let result = String(data: bytes, encoding: .utf8) { return (result, true) }
            bytes.removeLast()
        }
        return ("", true)
    }

    static func repliedAt(_ receipt: JSONValue?, after sent: Date, key: String) -> Date? {
        guard case .object(let fields)? = receipt, let text = fields[key]?.nonblankString else { return nil }
        let at = key == "ended_at" ? NativeTimestampFormat.parseISO8601(text) : NativeTimestampFormat.parseISO8601FractionalFirst(text)
        guard let at, at >= sent, at <= Date() else { return nil }
        return at
    }

    private static func state(_ text: String) -> String {
        let value = clipped(text.replacingOccurrences(of: "\0", with: ""), limit: 256).text
        return value.isEmpty ? "unknown" : value
    }
}
