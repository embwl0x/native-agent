import Foundation
// Blueprint: | `AgentJobStore+Attempt.swift` | The locked moves of a job's attempt: the claim taken before anything leaves, the stop saved once, and the ending saved for good |

struct JobHalted: Error, LocalizedError {
    var errorDescription: String? { "It was stopped before anything was sent." }
}

extension AgentJobStore {
    @discardableResult
    func claim(_ id: String, _ next: AgentJob.Attempt, after: String?, session: String?, interrupted: Bool) throws -> AgentJob {
        try update(id) { job in
            guard !job.state.isTerminal, let held = job.attempt, held.stop == nil else { throw JobHalted() }
            if held.id == next.id {
                guard held.sent == nil else { throw Failure(message: "This attempt already left. Nothing was sent again.") }
            } else {
                guard held.interrupted || (interrupted && held.ending == nil) else {
                    throw Failure(message: "The attempt before this one is not proved ended. Nothing was sent.")
                }
                job.request = nil
                job.check = nil
                job.checking = nil
                job.left = nil
                if job.report?.partial == true { job.report = nil }
                job.returnOwed = nil
                job.state = .working
            }
            job.attempt = next
            job.attempt?.after = after
            job.attempt?.sent = Date()
            if let session { job.session = session }
        }
    }

    enum StopAsk: Sendable { case first, again, check, notThatAttempt }

    func requestStop(_ id: String, attempt: String?, by asker: AgentJob.Attempt.Asker) throws -> (job: AgentJob, ask: StopAsk) {
        var ask = StopAsk.again
        let job = try update(id) {
            guard !$0.state.isTerminal, let held = $0.attempt, attempt == nil || attempt == held.id else { return ask = .notThatAttempt }
            if held.ending?.outcome == .finished, $0.done?.command != nil, $0.check == nil { return ask = .check }
            guard held.stop == nil, held.ending == nil || held.interrupted else { return }
            $0.attempt?.stop = Date()
            $0.attempt?.stopBy = asker
            ask = .first
        }
        return (job, ask)
    }

    func end(_ id: String, _ outcome: JobOutcome, theirs: Bool, unkept: Bool, report: AgentJob.Report?, seen: Date? = nil, changed: SessionExchange.Changed? = nil, transcript: Bool = false) throws -> AgentJob {
        try update(id) {
            if let changed, transcript, !$0.state.isTerminal || $0.attempt?.relay != nil {
                let combined = changed.including($0.attempt?.changed)
                $0.attempt?.changed = combined
            }
            if transcript, $0.attempt?.relay != nil {
                $0.observeTranscript(outcome, report: report)
                if $0.attempt?.relay?.reported != nil, !$0.state.isTerminal, $0.attempt?.stop == nil {
                    if $0.ending == nil { $0.attempt?.ending = .init(outcome: .finished, theirs: false, at: Date()) }
                    $0.attempt?.sight = nil
                    $0.attempt?.background?.over()
                    return
                }
                if $0.awaitingRelayReport {
                    switch outcome {
                    case .finished, .unknown: return
                    default: break
                    }
                }
            }
            guard !$0.state.isTerminal, let held = $0.attempt, held.ending == nil || held.interrupted else { return }
            if held.stop != nil, held.ending == nil, held.sight == nil, held.background?.told != nil {
                $0.attempt?.ending = .init(outcome: .finished, theirs: false, at: Date())
                $0.attempt?.sight = nil
                $0.attempt?.background?.over()
                $0.report?.partial = nil
                return
            }
            if outcome == .finished, held.background?.pending.isEmpty == false, held.stop == nil {
                throw Failure(message: "The attempt still has background work.")
            }
            if outcome == .finished, !$0.isOwn, held.relay?.pending == nil, held.arrivedAt == nil { $0.received(at: Date()) }
            if unkept { $0.attempt?.unkept = true }
            if case .stopped = outcome, held.stopBy != nil { $0.attempt?.stop = held.stop ?? Date() }
            if let report, held.relay?.reported == nil { $0.report = report }
            else if outcome == .finished, $0.report?.partial == true { $0.report = nil }
            switch outcome {
            case .unknown(_, let lost):
                if held.sight == nil {
                    $0.attempt?.sight = .init(why: lost ?? .unreadable, seen: seen ?? $0.updatedAt)
                }
                return
            case .interrupted where held.stop != nil, .notSent where held.stop != nil:
                let how = $0.stopAsker + (held.sent == nil ? " asked before anything was sent" : " asked, and its work ended")
                $0.attempt?.ending = .init(outcome: .stopped(how), theirs: false, at: Date())
            default: $0.attempt?.ending = .init(outcome: outcome, theirs: theirs, at: Date())
            }
            $0.attempt?.sight = nil
        }
    }
}

struct JobAttempt: Sendable {
    let dataRoot: URL
    let job: String
    let id: String
    let words: String
    private let brief: String
    let earlier: AgentJob.Attempt?
    var store: AgentJobStore { AgentJobStore(dataRoot: dataRoot) }

    init(_ job: AgentJob, dataRoot: URL) {
        self.dataRoot = dataRoot
        self.job = job.id
        let held = job.attempt
        earlier = held?.sent == nil ? nil : held
        id = held?.sent == nil ? held?.id ?? UUID().uuidString.lowercased() : UUID().uuidString.lowercased()
        let assignment = AgentJobs.assignment(job, dataRoot: dataRoot)
        brief = job.currentBrief
        words = earlier == nil ? assignment : Self.resuming(assignment)
    }

    static func resuming(_ assignment: String) -> String {
        """
        The app restarted before you finished this, so your turn ended early. Pick it up where you left off in this conversation and finish it. \
        The work, as it was last given to you:

        \(assignment)
        """
    }

    func claim(after: String?, session: String?, interrupted: Bool = false, ran: AgentJob.Ran? = nil, turn: String? = nil) throws {
        var next = AgentJob.Attempt(words: words, id: id)
        next.ran = ran
        next.turn = turn
        if words != brief { next.words = words }
        try store.claim(job, next, after: after, session: session, interrupted: interrupted)
    }
}
