import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob+Relay.swift` | The questions and the one report that come to this attempt's own reply address, during its turn or after, beside what its transcript says |

extension AgentJob {
    struct RelayReturn: Codable, Sendable, Equatable {
        struct Receipt: Codable, Sendable, Equatable {
            let request: String
            let digest: String
            var inReplyTo: String?
            var arrivedAt: Date?
            var sentFrom: String?
            var answers: String?
            var answersAt: Date?
        }

        let question: String
        let report: String
        var asked: Receipt?
        var answered: [Receipt]?
        var lastRelay: String?
        var pending: JobPermissionRequest?
        var answerAt: Date?
        var answerSession: String?
        var answerText: String?
        var reported: Receipt?
        var transcript: String?
        var other: Report?
        var otherSource: String?

        init() {
            question = "q." + UUID().uuidString.lowercased()
            report = "r." + UUID().uuidString.lowercased()
        }

        var line: String { "agent_message reply_to ask=\(question) report=\(report)" }

        func matches(_ address: String) -> Bool { question == address || report == address }

        mutating func compare(_ evidence: Report?, with primary: Report?, from source: String) {
            guard let evidence, evidence != primary else { return }
            other = evidence
            otherSource = source
        }
    }

    var awaitingRelayReport: Bool {
        state == .needsYou && attempt?.relay?.asked != nil && attempt?.relay?.reported == nil && attempt?.stop == nil
    }

    var transcriptRelay: String? { attempt?.relay?.lastRelay ?? attempt?.id }

    func stillAsking(_ pending: AgentJob) -> Bool {
        guard awaitingRelayReport, id == pending.id, contact == pending.contact, send == pending.send,
              attempt?.id == pending.attempt?.id, let relay = attempt?.relay, let original = pending.attempt?.relay else { return false }
        return relay.question == original.question && relay.report == original.report
            && relay.asked == original.asked && request?.id == relay.asked?.request
    }

    mutating func sendAnswer(_ pending: AgentJob, from boundary: ClaudeSessions.Sources.TranscriptBoundary,
                             relayID: String, text: String, session: String?) throws {
        guard stillAsking(pending), var relay = attempt?.relay, relay.asked != nil, relay.pending == nil else {
            throw JobRefusal("The question changed before I could record delivery.")
        }
        relay.answerText = try ProviderToolResultPage.redactedText(text)
        relay.answerAt = Date()
        relay.answerSession = session
        relay.pending = request
        relay.lastRelay = relayID
        relay.transcript = nil
        attempt?.relay = relay
        attempt?.after = boundary.marker
        attempt?.called = nil
        attempt?.arrivedAt = nil
        attempt?.answeringAt = nil
        relayDelivery = nil
        attempt?.sight = nil
        attempt?.sightTold = nil
        attempt?.background = nil
        send = .claude(session: boundary.inbox.id, boundary: boundary)
        request = nil
        returnOwed = nil
        report = nil
        say(.note, nil)
        state = .working
    }

    var awaitsRelayReceipt: Bool { !state.isTerminal || attempt?.relay?.reported != nil && attempt?.relay?.pending != nil }

    mutating func relayReceived(_ id: String, message: String?, at date: Date, answering: Bool = false, watching: Bool = true) {
        guard transcriptRelay == id, awaitsRelayReceipt, attempt?.stop == nil else { return }
        if let message { attempt?.called = message }
        if var relay = attempt?.relay, let pending = relay.pending, let asked = relay.asked, asked.request == pending.id {
            relay.answered = (relay.answered ?? []) + [asked]
            relay.asked = nil
            relay.pending = nil
            attempt?.relay = relay
        }
        if watching, attempt?.sight != nil, state == .working {
            returnOwed = nil
            attempt?.sight = nil
        }
        relayDelivery = .delivered
        received(at: date, answering: answering)
    }

    mutating func observeTranscript(_ outcome: JobOutcome, report evidence: Report?) {
        guard var relay = attempt?.relay else { return }
        relay.transcript = switch outcome {
        case .finished: "ended"
        case .unknown(_, let why): why?.rawValue ?? "unknown"
        case .interrupted, .stopped: "interrupted"
        case .failed: "failed"
        case .notSent: "not sent"
        }
        if relay.reported != nil { relay.compare(evidence, with: report, from: "transcript") }
        else if awaitingRelayReport, let evidence { report = evidence }
        attempt?.relay = relay
    }
}

extension AgentJobs {
    static func receiveRelay(_ address: String, request: String, text: String, root: URL) async throws {
        let store = AgentJobStore(dataRoot: root)
        guard let saved = try store.jobs().first(where: { $0.attempt?.relay?.matches(address) == true }), let held = saved.attempt, held.sent != nil,
              case .claude(let target, _)? = saved.send else {
            throw JobRefusal("No request of mine has that reply_to. Send it as an ordinary agent_message, without reply_to.")
        }
        let refusal = JobRefusal("That request is closed or already has its report. Send anything new as an ordinary agent_message, without reply_to.")
        let plain = try ProviderToolResultPage.redactedText(text)
        let asking = held.relay?.question == address
        let receipt = AgentJob.RelayReturn.Receipt(request: request.lowercased(), digest: SHA256Hex.of(utf8: text))
        let running = held.relay?.transcript == nil && held.background?.turnEndedAt == nil && held.sight == nil && !saved.outcomeUnknown
        var fresh = false
        let job = try store.update(saved.id) { job in
            guard job.attempt?.id == held.id, var relay = job.attempt?.relay, relay.matches(address),
                  try DataRootLife.isCurrent(job.lifeID, in: root) else { throw refusal }
            if let used = relay.answered?.first(where: { $0.request == receipt.request }) {
                guard asking, used.digest == receipt.digest else { throw refusal }
                return
            }
            if let used = asking ? relay.asked : relay.reported {
                guard used.request == receipt.request, used.digest == receipt.digest else { throw refusal }
                return
            }
            guard job.attempt?.stop == nil, job.state != .stopped, job.restored != true,
                  relay.asked?.request != receipt.request, relay.reported == nil else { throw refusal }
            var report = liveReport(plain)
            if !asking, report.truncated { report.whole = try store.saveReport(plain, for: job.id) }
            let answered = job.ending == .finished, settled = job.state.isTerminal
            if !asking, answered, let held = job.report, (held.whole ?? held.text) == (report.whole ?? report.text) {
                relay.reported = receipt
                job.attempt?.relay = relay
                return
            }
            guard answered ? !asking : job.ending == nil && job.judgment == nil && (!settled || job.outcomeUnknown) else { throw refusal }
            if settled { job.retaken = (job.retaken ?? 0) + 1 }
            job.state = .working
            job.endedAt = nil
            job.receivedIn = nil
            job.say(.detail, nil)
            if asking {
                var question = receipt
                question.inReplyTo = job.transcriptRelay
                question.sentFrom = job.messageSession
                (question.answers, question.answersAt) = (relay.answerText, relay.answerAt)
                job.received(at: Date(), answering: true)
                question.arrivedAt = job.attempt?.arrivedAt
                relay.asked = question
                job.request = .init(id: receipt.request, title: "Claude Code asks", subject: plain, asks: .agent,
                    how: "Reply with claude.send to session " + target, theirs: [.subject])
                job.state = .needsYou
            } else {
                if relay.pending == nil { job.received(at: Date(), answering: true) }
                relay.compare(job.report, with: report, from: "transcript")
                relay.reported = receipt
                job.report = report
                job.request = nil
                job.returnOwed = nil
                job.attempt?.relay = relay
                if answered {
                    fresh = settled
                    return
                }
                job.attempt?.background?.over()
                job.attempt?.ending = .init(outcome: .finished, theirs: false, at: Date())
                job.attempt?.sight = nil
            }
            job.attempt?.relay = relay
            job.returnOwed = asking ? true : nil
            fresh = true
        }
        guard fresh else { return }
        await NativeAgentCore.settle {
            if job.request != nil {
                follow(job.id, store: store, dataRoot: root)
                await announceQuestion(job, store: store, root: root)
            } else {
                await settle(job.id, .finished, store: store, dataRoot: root, register: AppToolExecutor.jobRegistrar(dataRoot: root))
                if !running { _ = await AgentJobFlights.shared.stop(job.id, dataRoot: root, how: .quit, waiting: false) }
            }
        }
    }

    static func liveReport(_ plain: String) -> AgentJob.Report {
        .init(text: String(plain.prefix(reportLimit)), truncated: plain.count > reportLimit, model: nil)
    }
}
