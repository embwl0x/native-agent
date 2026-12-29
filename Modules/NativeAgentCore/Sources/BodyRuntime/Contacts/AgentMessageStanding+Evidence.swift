import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentMessageStanding+Evidence.swift` | Finds a sent message by its own or its exchange's identity and reads its standing from that exchange's record, or from what its transcript row kept once the record let it go |

extension AgentMessageStanding {
    private static let gone: Set<String> = ["replied", "answered", "completed", "succeeded", "done", "delivered", "read", "enqueued", "submitted",
                                            "accepted", "running", "working", "sent"]
    private static let answered: Set<String> = ["replied", "answered"]
    private static let finished: Set<String> = ["completed", "succeeded", "done"]
    private static let lost: Set<String> = ["outcome_unknown", "delivery_unknown", "observation_unavailable", "unknown", "sending"]
    private static let ended: Set<String> = ["failed", "error", "refused", "denied", "interrupted", "unavailable", "session_unavailable",
                                             "reconnect_required", "invalid_arguments", "not_sent"]
    private static let stopped: Set<String> = ["cancelled", "canceled", "stopped"]

    struct Kept: Sendable {
        let row: AgentConversationRecord
        let exchange: AgentConversationExchange
    }

    struct Facts: Codable, Equatable, Sendable {
        var left: Bool?
        var heard: Bool?
        var arrivedAt: Date?
        var answered: Bool?
        var refused: Bool?
        var asked: Bool?
        var why: String?

        init(_ exchange: AgentConversationExchange) {
            left = exchange.left ?? (exchange.recipientEvidence == nil ? nil : true)
            heard = exchange.reachedRecipient || exchange.heard == true || exchange.deliveredAt != nil || exchange.replied || exchange.partialReply != nil
                || exchange.firstActivityAt != nil ? true : nil
            arrivedAt = exchange.deliveredAt ?? exchange.firstActivityAt
            refused = exchange.peerRefused
            answered = exchange.replied && refused != true ? true : nil
            asked = exchange.expectsReply
            why = exchange.why
        }

        init?(_ line: ContactThread.Line) {
            guard let saved = try? line.metadata["sendFacts"]?.decoded(as: Self.self) else { return nil }
            self = saved
        }
    }

    public struct Moved: NotificationCenter.AsyncMessage {
        public typealias Subject = NSString
        public let session: String

        static func post(_ session: String) {
            NotificationCenter.default.post(Self(session: session), subject: session as NSString)
        }

        public static func makeMessage(_ note: Notification) -> Self? {
            (note.object as? String).map { Self(session: $0) }
        }

        public static func makeNotification(_ message: Self) -> Notification {
            Notification(name: name, object: message.session)
        }
    }

    static func savedWord(_ fields: [String: JSONValue]) -> String? {
        if let word = fields["message_facts"]?.objectValue?["standing"]?.stringValue { return word }
        if keptHere(fields) { return pending }
        switch fields["status"]?.stringValue ?? fields["state"]?.stringValue {
        case "answered", "replied": return "Answered"
        default: return nil
        }
    }

    static func keptHere(_ fields: [String: JSONValue]) -> Bool {
        let facts = fields["message_facts"]?.objectValue
        if facts?["departure"] != nil || facts?["reached"]?.objectValue?["state"] == .string("observed") { return false }
        return fields["delivery"] == .string("held") || fields["queued"] == .bool(true) || ["state", "status"].contains {
            fields[$0] == .string("queued") || fields[$0] == .string("held")
        }
    }

    public static func mentionsSend(_ message: ChatMessage) -> Bool {
        guard message.role == "tool", let metadata = message.metadata else { return false }
        return metadata.resultSummary?.contains("exchange") == true || metadata.resultSummary?.contains("message_facts") == true
            || metadata.resultSummary?.contains("queued_id") == true
            || metadata.receiptActs?.contains { $0.messageFacts != nil } == true
    }

    public static func words(in session: String?, root: URL) throws -> [String: String] {
        let rows = try AgentConversationStore(dataRoot: root).recordsUnlocked()
        var words: [String: String] = [:]
        for row in rows {
            for exchange in row.exchanges ?? [] where session == nil || (exchange.scopeSessionID ?? row.scopeSessionID) == session {
                words[exchange.id] = of(exchange, in: row, contact: row.name, root: root).datedWord
            }
            if let queued = row.queued, !queued.isEmpty, let flight = AgentContactFlight(row, live: nil) {
                for item in flight.queued where session == nil || (queued.first { $0.id == item.id }?.scopeSessionID ?? row.scopeSessionID) == session {
                    words[item.id] = item.standing(contact: row.name).word
                }
            }
        }
        do {
            for job in try AgentJobStore(dataRoot: root).jobs() {
                guard let id = job.messageID else { continue }
                if session == nil || job.messageSession == session { words[id] = job.messageStanding?.datedWord }
                let relay = job.attempt?.relay
                let questions = (relay?.answered ?? []) + [relay?.asked].compactMap { $0 }
                for question in questions {
                    guard let previous = question.inReplyTo, previous != id,
                          session == nil || (question.sentFrom ?? job.commission.session) == session else { continue }
                    words[previous] = Self(departure: .left, heard: true, answer: .came, contact: job.name,
                                           arrivedAt: question.arrivedAt).datedWord
                }
            }
        } catch { AgentJobs.unkept("jobs", "read send receipts", error) }
        do {
            let arrivals = try ReplyCompletionLedger.arrivals(in: session, root: root)
            words.merge(arrivals) { _, receipt in receipt }
        } catch { AgentJobs.unkept("replies", "read destination receipts", error) }
        return words
    }

    static func ledger(_ rows: [AgentConversationRecord]) -> [String: Kept] {
        Dictionary(rows.flatMap { row in (row.exchanges ?? []).map { ($0.id, Kept(row: row, exchange: $0)) } },
                   uniquingKeysWith: { first, _ in first })
    }

    static func kept(_ send: String, in rows: [AgentConversationRecord]) -> Kept? {
        for row in rows {
            if let exchange = row.exchanges?.first(where: { $0.id == send }) { return Kept(row: row, exchange: exchange) }
        }
        return nil
    }

    static func recorded(_ send: String, root: URL) throws -> (agent: String, message: Experience)? {
        guard let message = try ExperienceStore.at(root).recordedExperience(send), message.kind == .message,
              message.evidence.contains(where: { $0.source == "agents/conversations" }),
              message.addressedTo.count == 1, let to = message.addressedTo.first, to.hasPrefix("agent:") else { return nil }
        return (String(to.dropFirst(6)), message)
    }

    static func recorded(_ message: Experience, contact: String) -> Self {
        let accepted = message.owes["accept"]?.phase == .accepted
        let reason = message.owes["answer"]?.reason ?? message.owes["accept"]?.reason
        let answer: Answer = switch reason {
        case .failed: .ended
        case .cancelled: .stopped
        case .answered: .came
        default: .unknown
        }
        let left: Departure = accepted ? .left : message.owes["deliver"]?.reason == .failed ? .stayed : .unknown
        return Self(departure: left, heard: accepted, answer: answer, contact: contact,
                    why: reason.map { "The message record says " + $0.rawValue + "." })
    }

    static func find(message: String?, exchange: String?, root: URL) throws -> (exchange: String, standing: Self)? {
        guard message != nil || exchange != nil else { return nil }
        for row in try AgentConversationStore(dataRoot: root).records() {
            if let item = AgentContactFlight(row, live: nil)?.queued.first(where: { $0.id == exchange || message != nil && $0.message == message }) {
                return (item.id, item.standing(contact: row.name))
            }
            if let kept = row.exchanges?.last(where: {
                $0.id == exchange || message != nil && $0.personMessageID == message
            }) { return (kept.id, of(kept, in: row, contact: row.name, root: root)) }
        }
        return nil
    }

    static func find(message: String, to contact: String, root: URL) throws -> (exchange: String, standing: Self)? {
        guard contact.hasPrefix("peer:") else { return nil }
        let owner = String(contact.dropFirst(5))
        let lines = try ContactThread.mergedLines(dataRoot: root, owner: owner, identity: AgentContactIdentity(dataRoot: root))
        guard let line = lines.last(where: { $0.metadata["personMessageID"]?.stringValue == message }), let send = line.sendID else { return nil }
        let name = try AgentPeerStore(dataRoot: root).list().first { $0.id == owner }?.name ?? "this contact"
        return (send, of(send, kept: nil, line: line, contact: name, answered: lines.contains { $0.answers == send }))
    }

    static func current(_ row: AgentConversationRecord, contact: String, root: URL, answered: Bool = false, working: Bool = false) -> Self? {
        row.exchanges?.last { $0.id == row.operationID }.map {
            of($0, in: row, contact: contact, root: root, answered: answered, working: working)
        }
    }

    static func dot(_ contact: String, heard: Bool, available: Bool) -> Self {
        Self(departure: .left, heard: heard, answer: available ? .awaited : .none, contact: contact)
    }

    static func unread(_ contact: String, answered: Bool, fetched: Bool, why: String) -> Self {
        Self(departure: answered || fetched ? .left : .unread, heard: answered || fetched, answer: answered ? .came : .unknown,
             contact: contact, why: answered ? nil : why)
    }

    static func of(_ send: String, kept: Kept?, line: ContactThread.Line, contact: String, answered: Bool, working: Bool = false) -> Self {
        if let kept {
            return of(kept.exchange, in: kept.row, contact: contact, answered: answered, fetched: line.fetched,
                      working: working && kept.row.operationID == send)
        }
        return self.kept(line.sendState, facts: Facts(line), contact: contact, answered: answered, fetched: line.fetched)
    }

    static func of(_ exchange: AgentConversationExchange, in row: AgentConversationRecord, contact: String, root: URL,
                   answered: Bool = false, working: Bool = false) -> Self {
        of(exchange, in: row, contact: contact, answered: answered || exchange.heldAnswerID(in: row, root: root) != nil, working: working)
    }

    static func of(_ exchange: AgentConversationExchange, in row: AgentConversationRecord, contact: String,
                   answered: Bool, fetched: Bool = false, working: Bool = false) -> Self {
        let current = exchange.id == row.operationID
        let sending = (current ? row.phase : exchange.phase) == "sending"
        let settled = current && !sending
        let status = settled ? row.sendStatus : exchange.status
        let evidence = settled ? row.sendEvidence : [:]
        let facts = Facts(exchange)
        let activity = exchange.firstActivityAt ?? (current ? row.live?.firstActivityAt : nil)
        let heard = fetched || working || activity != nil || facts.heard == true || row.acceptedHeldSend(exchange.id) || settled && exchange.acknowledged(in: row)
        let left = settled ? AgentConversationExchange.departed(evidence, outgoing: exchange.recipientEvidence != nil) ?? exchange.left
            : facts.left
        let why = settled ? AgentConversationExchange.trouble(row) : exchange.why
        let stop = current ? row.stop.flatMap { $0.operationID == exchange.id ? $0 : nil } : nil
        let asked = current ? row.awaitsReply : exchange.expectsReply != false
        var standing = Self(departure: .unknown, heard: heard, answer: .none, contact: contact, why: why,
                            arrivedAt: row.reachedAt(exchange.id) ?? activity,
                            answering: working || activity != nil || exchange.partialReply != nil)
        if row.peerRefused && settled || facts.refused == true {
            return Self(departure: .left, heard: true, answer: .refused, contact: contact, why: why, arrivedAt: standing.arrivedAt)
        }
        if answered || exchange.replied {
            standing.departure = .left; standing.heard = true; standing.answer = .came
            return standing
        }
        if current, sending, !heard, left != true { standing.departure = .going; standing.answer = .awaited; return standing }
        standing.departure = departure(status: status, left: left, heard: heard, starting: current && row.phase == "waiting",
                                        waits: status != "held" || row.heldIsAwaited)
        if standing.departure == .held || standing.departure == .unclaimed { standing.why = nil }
        if let stop, stop.outcome == .stopped || stop.outcome == .released {
            standing.answer = .stopped
            standing.why = why == stop.detail ? nil : why
        } else if settled, AgentConversationSession.mayHaveReached(evidence) {
            standing.answer = .unknown
        } else if current, row.phase == "waiting" || sending || evidence["reply_observation"] == .string("running") {
            standing.answer = asked ? .awaited : .unasked
        } else {
            standing.answer = answer(status: status, asked: asked, failed: settled && row.sendFailed)
        }
        return standing
    }

    static func kept(_ status: String?, facts: Facts?, contact: String, answered: Bool, fetched: Bool) -> Self {
        let status = status ?? "outcome_unknown"
        if facts?.refused == true {
            return Self(departure: .left, heard: true, answer: .refused, contact: contact, why: facts?.why)
        }
        if answered || facts?.answered == true || Self.answered.contains(status) {
            return Self(departure: .left, heard: true, answer: .came, contact: contact, arrivedAt: facts?.arrivedAt)
        }
        let heard = fetched || facts?.heard == true || status == "delivered"
        return Self(departure: departure(status: status, left: facts?.left, heard: heard, starting: false, waits: false), heard: heard,
                    answer: answer(status: status, asked: facts?.asked != false, failed: false), contact: contact, why: facts?.why, arrivedAt: facts?.arrivedAt)
    }

    private static func departure(status: String, left: Bool?, heard: Bool, starting: Bool, waits: Bool) -> Departure {
        if heard { return .left }
        if AgentConversationRecord.approvalWaits(status) { return .approval }
        switch status {
        case "held": return waits ? .held : .unclaimed
        case "delivering": return .going
        case "not_sent": return .stayed
        case AgentConversationStore.heldDeliveryUnknown: return .unknown
        default: break
        }
        if let left { return left ? .left : .stayed }
        if gone.contains(status) { return .left }
        return starting ? .going : .unknown
    }

    private static func answer(status: String, asked: Bool, failed: Bool) -> Answer {
        if answered.contains(status) { return .came }
        if stopped.contains(status) { return .stopped }
        if !asked { return .unasked }
        if lost.contains(status) { return .unknown }
        return failed || ended.contains(status) || finished.contains(status) ? .ended : .none
    }
}

extension AgentConversationExchange {
    private static let reasonLimit = 480

    static func departed(_ evidence: [String: JSONValue], outgoing: Bool) -> Bool? {
        if outgoing { return true }
        if case .bool(let sent)? = evidence["sent"] { return sent }
        return evidence["execution"] == .string("not_run") || evidence["effects"] == .string("none") ? false : nil
    }

    static func reason(_ evidence: [String: JSONValue]) -> String? {
        ["detail", "error", "execution_error"].lazy.compactMap { evidence[$0]?.nonblankString }.first
            .map { clipped(NativeAgentSecretRedactor.redactText($0), limit: reasonLimit) }.map { $0.truncated ? $0.text + "…" : $0.text }
    }

    static func trouble(_ row: AgentConversationRecord) -> String? {
        let evidence = row.sendEvidence
        return row.sendFailed || AgentConversationSession.mayHaveReached(evidence) ? reason(evidence) : nil
    }

    static func reachedRecipient(_ evidence: [String: JSONValue]?) -> Bool {
        guard let boundary = evidence?["boundary"]?.nonblankString else { return false }
        return evidence?["state"] == .string("observed") && evidence?["id"]?.nonblankString != nil
            && !boundary.hasSuffix("outgoing_row")
    }

    var reachedRecipient: Bool { Self.reachedRecipient(recipientEvidence?.objectValue) }

    func heldAnswerID(in row: AgentConversationRecord, root: URL, held: HeldSend? = nil) -> String? {
        guard row.agent.hasPrefix("peer:"), held != nil || id == row.operationID && AgentConversationSession.heldSend(row)
            || row.heldDeliveredAt?[id] != nil || AgentConversationStore.retainsHeldDelivery(status) || status == "delivered" else { return nil }
        guard let record = held ?? HeldSends(dataRoot: root).standing(id), record.id.caseInsensitiveCompare(id) == .orderedSame else { return nil }
        return record.answerID(for: row.agent, row: row.id)
    }

    func acknowledged(in row: AgentConversationRecord) -> Bool {
        return AgentConversationDelivery.deliveredAt(self, in: row) != nil || AgentConversationDelivery.accepted(row) || reachedRecipient
    }

    mutating func keepStanding(_ row: AgentConversationRecord) {
        let evidence = row.sendEvidence
        left = Self.departed(evidence, outgoing: recipientEvidence != nil)
        if acknowledged(in: row) || firstActivityAt != nil || row.peerRefused || replied || partialReply != nil {
            heard = true
            if deliveredAt == nil {
                let confirmed = Self.repliedAt(row.receipt, after: sentAt, key: "delivered_at")
                deliveredAt = confirmed ?? firstActivityAt ?? Date()
            }
        }
        peerRefused = row.peerRefused ? true : nil
        why = Self.trouble(row)
    }
}
