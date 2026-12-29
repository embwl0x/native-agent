import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `AgentJobs+Stop.swift` | Save one stop on a job's open attempt or stop only its check, ask the other side, and say what it answered: stopped, already finished or not confirmed. |

extension AgentJobs {
    static func stop(_ job: AgentJob, attempt: String?, turn: Turn, store: AgentJobStore, dataRoot: URL) async throws -> JSONValue {
        let flights = AgentJobFlights.shared
        let asked = try store.requestStop(job.id, attempt: attempt, by: tapped(turn))
        var now = asked.job
        guard asked.ask != .notThatAttempt else {
            return try untouched(now, now.state.isTerminal ? "It had already ended. Nothing was stopped and its ending is untouched."
                : "It is on another attempt now than the one you named. Nothing was stopped.", turn: turn, dataRoot: dataRoot)
        }
        if asked.ask == .check {
            _ = await flights.stop(job.id, dataRoot: dataRoot, how: .stop, waiting: turn.verifiedSessionID != job.id)
            now = try store.job(job.id)
            var entry = view(now, jobs: nil, dataRoot: dataRoot, reading: turn)
            now.observed(by: turn)
            let cut = now.check?.verdict == .unfinished
            entry.stopped = cut ? true : now.state.isTerminal ? false : nil
            if cut { entry.detail = "The check stopped. What the job left is as it was." }
            return try entry.answer(status: cut ? "completed" : now.state.isTerminal ? "already_finished" : "stop_unconfirmed",
                                    ["effects": .string(cut ? "occurred" : now.state.isTerminal ? "none" : "unknown")])
        }
        let first = asked.ask == .first
        if first || (now.attempt?.stop != nil && now.ending == nil) {
            let how: JobHalt = first ? .stop : .quit, waiting = turn.verifiedSessionID != job.id
            if await !flights.stop(job.id, dataRoot: dataRoot, how: how, waiting: waiting) { await stopUnattended(now, store: store, dataRoot: dataRoot) }
            now = try store.job(job.id)
        }
        now.observed(by: turn)
        return try receipt(now, first: first, dataRoot: dataRoot)
    }

    static func tapped(_ turn: Turn) -> AgentJob.Attempt.Asker {
        if case .tap? = turn.personAct?.by { .user } else { .agent }
    }

    private static func stopUnattended(_ job: AgentJob, store: AgentJobStore, dataRoot: URL) async {
        let register = AppToolExecutor.jobRegistrar(dataRoot: dataRoot), told = job.attempt?.stopBy != .user
        if job.isOwn, job.state == .needsYou, let resumes = job.request?.resumes {
            guard job.isContinuing else {
                let ending = JobOutcome.stopped(job.stopAsker + " asked while it waited for the user's answer, and nothing of it was running")
                return await NativeAgentCore.settle { await settle(job.id, ending, told: told, store: store, dataRoot: dataRoot, register: register) }
            }
            do { try await ChatCancelFlag.save(ChatCancelFlag.request(dataRoot: dataRoot, sessionId: job.id, runIDs: [resumes])) }
            catch { unkept(job.id, "stop the turn that continues it", error) }
            return
        }
        if job.attempt?.sent != nil, job.ending == nil, job.send == nil, !job.isOwn, job.session != nil,
           let peer = try? AgentPeerStore(dataRoot: dataRoot).list().first(where: { $0.id == job.contact }), A2AJobDoor().serves(peer) {
            _ = await begin(job.id, dataRoot: dataRoot, fresh: false, register: register) {
                try await A2AJobDoor().start(Self.start(job, peer: peer, dataRoot: dataRoot))
            }
            _ = await AgentJobFlights.shared.stop(job.id, dataRoot: dataRoot, how: .stop)
            return
        }
        let ending: JobOutcome = job.attempt?.sent == nil || job.attempt?.interrupted == true ? .notSent("it was stopped first")
            : .unknown("No run of it is live in this app.")
        await NativeAgentCore.settle { await settle(job.id, ending, told: told, store: store, dataRoot: dataRoot, register: register) }
    }

    private static func receipt(_ job: AgentJob, first: Bool, dataRoot: URL) throws -> JSONValue {
        var entry = JobEntry(named: job)
        entry.messageFacts = job.messageFacts
        func answer(_ status: String, _ stopped: Bool?, _ detail: String) throws -> JSONValue {
            entry.stopped = stopped
            entry.detail = detail
            return try entry.answer(status: status, ["effects": .string(first ? "occurred" : "none")])
        }
        let who = job.isOwn ? "your line" : job.name
        if job.send != nil, job.state == .stopped, job.stopStands {
            return try answer("completed", true, "Observation ended. The remote message and session were left alone. Nothing was resent.")
        }
        switch job.ending {
        case .finished? where first && job.attempt?.stop != nil && job.attempt?.background?.told != nil:
            return try answer("completed", false, "Taken as finished. What it said stands as its answer."
                + (job.send == nil ? "" : " What it left running there goes on."))
        case .stopped? where job.stopStands && first:
            return try answer("completed", true, (job.detail ?? "Stopped") + ". Nothing was resent.")
        case nil where job.attempt?.stop != nil, .interrupted? where job.attempt?.stop != nil:
            entry.readWith = look(job, dataRoot: dataRoot)
            return try answer("stop_unconfirmed", nil, TodayWords.capitalizedFirst(job.stopAsker) + " asked it to stop. Whether \(who) stopped is not confirmed"
                + (job.state.isTerminal ? "." : (job.note.map { ": " + $0 } ?? ".") + " It is still followed; stop it again to end the following.")
                + " Nothing was resent.")
        case let ending? where !job.state.isTerminal:
            return try answer("already_finished", false, "It had already ended\(ending == .finished ? " and its result is being taken in here" : ""). "
                + "Nothing was stopped, and its ending comes back to you.")
        default:
            return try answer("already_finished", false,
                              "This job already ended: \(job.state.rawValue). Nothing was stopped.")
        }
    }

    static func look(_ job: AgentJob, dataRoot: URL) -> ActionCall? {
        guard !job.isOwn, job.send == nil, let session = job.session else { return nil }
        func call(_ action: String, _ key: String) -> ActionCall {
            ActionCall(action: action, args: ["agent": .string(job.agent), key: .string(session)])
        }
        guard let peer = try? AgentPeerStore(dataRoot: dataRoot).list().first(where: { $0.id == job.contact }) else { return nil }
        if peer.transport == .a2a { return call("agent.read", "task_id") }
        return switch JobDoors.flags(peer) {
        case .codex: call("codex.read", "thread")
        case .claude: call("claude.read", "session")
        default: nil
        }
    }
}
