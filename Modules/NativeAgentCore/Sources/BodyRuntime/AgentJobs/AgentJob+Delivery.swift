import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob+Delivery.swift` | Read the message of one attempt from the recipient’s evidence, separately from the job’s check, judgment and watch |

extension AgentJob {
    mutating func received(at date: Date, answering: Bool = false) {
        guard let held = attempt, held.sent != nil else { return }
        let at = min(max(date, held.relay?.answerAt ?? startedAt), Date())
        if at < (held.arrivedAt ?? .distantFuture) { attempt?.arrivedAt = at }
        if answering, at < (held.answeringAt ?? .distantFuture) { attempt?.answeringAt = at }
    }

    var canWithdraw: Bool { codexTurn == nil && attempt?.withdrawnAt == nil && (!state.isTerminal || state == .stopped) }

    var messageID: String? { isOwn ? nil : transcriptRelay }
    var messageSession: String? { attempt?.relay?.answerSession ?? commission.session }

    func matchesClaudeSend(_ session: String, after: String, scope: String) -> Bool {
        guard case .claude(let target, let boundary?)? = send, target == session, messageSession == scope else { return false }
        return boundary.marker == after || attempt?.called == after || transcriptRelay == after
    }

    var messageStanding: AgentMessageStanding? {
        guard !isOwn, let attempt else { return nil }
        if attempt.withdrawnAt != nil {
            return .init(departure: .stayed, heard: false, answer: .stopped, contact: name, observation: "Withdrawn before pickup")
        }
        if let at = attempt.refusedAt {
            return .init(departure: .left, heard: true, answer: .refused, contact: name, arrivedAt: attempt.arrivedAt ?? at)
        }
        if relayDelivery == .refused { return .init(departure: .stayed, heard: false, answer: .refused, contact: name, observation: "Relay refused") }
        let answered = attempt.relay?.pending == nil && (attempt.relay?.reported != nil || attempt.relay?.asked != nil
            || report != nil && report?.partial != true && ending == .finished)
        let heard = answered || attempt.arrivedAt != nil || attempt.answeringAt != nil || codexTurn != nil
            || relayDelivery == .delivered || ending == .finished && attempt.relay?.pending == nil
        var value = AgentMessageStanding(departure: heard ? .left : .unknown, heard: heard,
                                         answer: answered ? .came : .awaited, contact: name, arrivedAt: attempt.arrivedAt)
        if case .notSent? = ending, !heard { value.departure = .stayed }
        else if !heard, attempt.sent == nil { value.departure = .going }
        else if !heard, codexWait == .queued || relayDelivery == .held && attempt.sight == nil { value.departure = .queued }
        if !answered {
            if attempt.sight != nil || state.isTerminal || ending != nil { value.answer = stopStands ? .stopped : .unknown }
            else { value.answering = attempt.answeringAt != nil || codexTurn != nil }
        }
        if value.departure == .queued {
            value.observation = relayDelivery == .held ? "Held for acceptance" : "Queued in Codex"
        } else if value.departure == .unknown {
            value.observation = switch send {
            case .claude: relayDelivery == .held ? "Claude held it. I haven’t seen it accepted in the session" : "I haven’t seen the matching Claude message or relay receipt"
            case .codex: switch codexQueue?.review {
            case _ where codexQueue == nil: "I haven’t seen the matching Codex turn or queue entry"
            case .unconfirmed?: "It left Codex’s queue and I haven’t seen a turn with it"
            default: "Codex queued it. I haven’t seen the matching turn"
            }
            case nil: "I haven’t seen a receipt from " + name
            }
        } else if value.heard && value.answer == .awaited && !value.answering {
            value.observation = "Arrived"
        }
        return value
    }

    var messageWord: String { messageStanding?.word ?? "" }

    var contactMessages: [AgentContactThreadLine] {
        guard let attempt, let current = messageStanding, let key = messageID else { return [] }
        let relay = attempt.relay
        func line(_ message: String, _ text: String, _ at: Date, _ standing: AgentMessageStanding) -> AgentContactThreadLine {
            AgentContactThreadLine(id: id + ":" + message, fromAgent: true, text: text, at: at, sendID: message, standing: standing)
        }
        guard relay?.lastRelay != nil else { return [line(key, brief, startedAt, current)] }
        let first = relay?.answered?.first ?? relay?.asked
        let original = AgentMessageStanding(departure: .left, heard: true, answer: .came, contact: name, arrivedAt: first?.arrivedAt)
        var lines = [line(attempt.id, brief, startedAt, original)]
        for question in (relay?.answered ?? []) + [relay?.asked].compactMap({ $0 }) {
            guard let id = question.inReplyTo, id != key, let text = question.answers, let at = question.answersAt else { continue }
            lines.append(line(id, text, at, AgentMessageStanding(departure: .left, heard: true, answer: .came, contact: name, arrivedAt: question.arrivedAt)))
        }
        if let text = relay?.answerText, let at = relay?.answerAt { lines.append(line(key, text, at, current)) }
        return lines
    }

    var messageFacts: JSONValue? {
        guard let key = messageID, let value = messageStanding else { return nil }
        let witness = attempt?.called ?? key
        let reached = value.heard ? MessageFacts.evidence("recipient_receipt", witness)
            : value.departure == .stayed ? MessageFacts.evidence("not_sent", key, state: "failed") : nil
        let read = value.answer == .came ? MessageFacts.evidence("attributed_contact_answer", key) : nil
        var facts = JSONValue.objectOrEmpty(MessageFacts.project(id: key, accepted: MessageFacts.evidence("local_job", id),
            reached: reached, read: read, readWith: MessageFacts.locator(readWith.action, readWith.args)))
        facts["standing"] = .string(messageWord)
        facts["delivered_at"] = value.arrivedAt.map { .string(NativeTimestampFormat.fractionalZulu($0)) }
        return .object(facts)
    }
}

extension AgentJobs {
    static func automaticRead(_ call: ActionCall, prior: JSONValue?, scope: String?, root: URL) -> ActionCall? {
        if call.action == "claude.read", let after = call.args["after"]?.nonblankString {
            guard let session = SessionStory.identifier(prior?.objectValue?["session"] ?? call.args["session"]), let scope,
                  let sends = try? AgentJobStore(dataRoot: root).jobs().filter({ $0.matchesClaudeSend(session, after: after, scope: scope) }),
                  sends.count == 1, let job = sends.first else { return nil }
            if job.state.isTerminal, !job.endingUnknown, job.judgment == "accepted", job.retaken == nil { return nil }
            return job.readWith
        }
        guard call.action == "agent.read", call.args["job"] != nil else { return call }
        var args = call.args
        args["wait_seconds"] = nil
        args["attempt"] = nil
        guard let fields = prior?.objectValue, let id = fields["job"]?.nonblankString,
              let attempt = fields["attempt"]?.nonblankString, let current = try? AgentJobStore(dataRoot: root).job(id) else {
            return ActionCall(action: call.action, args: args)
        }
        if current.state.isTerminal, !current.endingUnknown, current.attempt?.id == attempt, current.judgment == "accepted",
           fields["ending"] == .string(current.returnOnce) || fields["ending"] == nil && current.retaken == nil { return nil }
        args = current.readWith.args
        args["destination"] = call.args["destination"]
        return ActionCall(action: "agent.read", args: args)
    }
}
