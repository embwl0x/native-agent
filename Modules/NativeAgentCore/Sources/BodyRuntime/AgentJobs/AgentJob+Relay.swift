import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob+Relay.swift` | Successive questions and one report from the live Claude caller of this attempt, reconciled with the transcript under the job lock |

extension AgentJob {
    struct RelayReturn: Codable, Sendable, Equatable {
        struct Receipt: Codable, Sendable, Equatable {
            let request: String
            let digest: String
        }

        let caller: String
        let question: String
        let report: String
        var asked: Receipt?
        var answered: [Receipt]?
        var lastRelay: String?
        var reported: Receipt?
        var transcript: String?
        var other: Report?
        var otherSource: String?

        init(caller: String) {
            self.caller = caller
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
        return relay.caller == original.caller && relay.question == original.question && relay.report == original.report
            && relay.asked == original.asked && request?.id == relay.asked?.request
    }

    mutating func answeredRelay(_ pending: AgentJob, from boundary: ClaudeSessions.Sources.TranscriptBoundary,
                               relayID: String, message: String) throws {
        guard stillAsking(pending), var relay = attempt?.relay, let asked = relay.asked else {
            throw JobRefusal("The question changed before I could record delivery.")
        }
        relay.answered = (relay.answered ?? []) + [asked]
        relay.asked = nil
        relay.lastRelay = relayID
        relay.transcript = nil
        attempt?.relay = relay
        attempt?.after = boundary.marker
        attempt?.called = message
        attempt?.sight = nil
        send = .claude(session: boundary.inbox.id, boundary: boundary)
        request = nil
        returnOwed = nil
        report = nil
        say(.note, nil)
        state = .working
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
    static func receiveRelay(_ address: String, request: String, text: String, peer: String?, caller: ContactCaller?, root: URL) async throws {
        let store = AgentJobStore(dataRoot: root)
        let refusal = JobRefusal("No matching open relay for this caller and reply_to.")
        guard let peer, let caller else { throw refusal }
        let session = caller.conversation(peer: peer)
        let matches = try store.jobs().filter {
            $0.contact == peer && $0.attempt?.relay?.caller == session && $0.attempt?.relay?.matches(address) == true
        }
        guard matches.count == 1, let saved = matches.first, let held = saved.attempt, held.sent != nil,
              case .claude(let target, let boundary?)? = saved.send, target == boundary.inbox.id, boundary.inbox.pid == Int(caller.pid),
              try caller.isLive(), try JobDoors.SessionContact.claude.select(saved.agent, root: root).id == peer else { throw refusal }
        let sources = ClaudeSessions.Sources(home: InstallPaths.current.home, root: root, turn: Turn(root: root))
        let inbox = try await sources.address(boundary.inbox)
        guard SHA256Hex.of(utf8: inbox) == boundary.addressDigest else { throw refusal }
        let plain = try ProviderToolResultPage.redactedText(text)
        let asking = held.relay?.question == address
        let receipt = AgentJob.RelayReturn.Receipt(request: request.lowercased(), digest: SHA256Hex.of(utf8: text))
        var fresh = false
        let job = try store.update(saved.id) { job in
            guard job.contact == peer, case .claude(let sessionID, let current?)? = job.send, sessionID == target,
                  current.inbox == boundary.inbox, current.addressDigest == boundary.addressDigest,
                  job.attempt?.id == held.id, var relay = job.attempt?.relay,
                  relay.caller == session, relay.matches(address), try DataRootLife.isCurrent(job.lifeID, in: root) else { throw refusal }
            if let used = relay.answered?.first(where: { $0.request == receipt.request }) {
                guard asking, used == receipt else { throw refusal }
                return
            }
            if let used = asking ? relay.asked : relay.reported {
                guard used == receipt else { throw refusal }
                return
            }
            guard job.attempt?.stop == nil, job.state != .stopped, job.restored != true,
                  relay.asked?.request != receipt.request, relay.reported == nil else { throw refusal }
            var report = liveReport(plain)
            if !asking, report.truncated { report.whole = try store.saveReport(plain, for: job.id) }
            if !asking, job.ending == .finished {
                if job.report == nil, job.judgment == nil { job.report = report; job.say(.detail, nil) }
                else { relay.compare(report, with: job.report, from: "agent_message") }
                relay.reported = receipt
                job.attempt?.relay = relay
                return
            }
            guard job.ending == nil, job.judgment == nil, !job.state.isTerminal || job.outcomeUnknown else { throw refusal }
            if job.state.isTerminal { job.retaken = (job.retaken ?? 0) + 1 }
            job.state = .working
            job.endedAt = nil
            job.receivedIn = nil
            job.say(.detail, nil)
            if asking {
                relay.asked = receipt
                job.request = .init(id: receipt.request, title: "Claude Code asks", subject: plain, asks: .agent,
                    how: "Reply with claude.send to session " + target, theirs: [.subject])
                job.state = .needsYou
            } else {
                relay.compare(job.report, with: report, from: "transcript")
                relay.reported = receipt
                job.report = report
                job.attempt?.ending = .init(outcome: .finished, theirs: false, at: Date())
                job.attempt?.sight = nil
                job.request = nil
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
            }
        }
    }

    static func liveReport(_ plain: String) -> AgentJob.Report {
        .init(text: String(plain.prefix(reportLimit)), truncated: plain.count > reportLimit, model: nil)
    }
}
