import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import SenseCore
import Synchronization
// Blueprint: | `AgentJobs+Await.swift` | One listener for commissioned jobs and live sends, full peer readings and checked whole receipts for the agent's own lines |

extension AgentJobs {
    static func awaitEnd(input: [String: JSONValue], turn: Turn, session: String, audience: AgentScreen.WorkAudience, dataRoot: URL) async throws -> JSONValue {
        let list = input["await_jobs"] ?? .null
        let single = list == .null
        let path = single ? "job" : "await_jobs"
        let accepted = single ? #"app {action:"agent.read",args:{job:"<job id>",wait_seconds:60}}"#
            : #"app {action:"agent.read",args:{await_jobs:["<job id>"]}}"#
        let allowed = single ? ["job", "agent", "attempt"] : ["await_jobs", "agent"]
        let conflicting = input.filter { key, value in
            !allowed.contains(key) && key != "wait_seconds" && key != "session_id" && !key.hasPrefix("__")
                && value != .null && value.stringValue?.trimmingCharacters(in: .whitespaces) != ""
        }.keys.sorted()
        if let key = conflicting.first {
            throw ToolFailureError("Read \(key) separately from a job wait. Nothing was read.", argumentPath: key, accepted: accepted, effects: .none)
        }
        let given = input["wait_seconds"] ?? .null
        let asked = AskedWait(given, least: 1, longest: 300)
        guard asked != nil || given == .null && !single else {
            throw ToolFailureError("wait_seconds must be an integer from 1 to 300. Nothing was read.", argumentPath: "wait_seconds",
                accepted: accepted, effects: .none)
        }
        let items = single ? [input["job"] ?? .null] : list.arrayValue ?? []
        guard !items.isEmpty else {
            throw ToolFailureError("await_jobs needs job ids.", argumentPath: path, accepted: accepted, effects: .none)
        }
        let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
        var named: [AgentJob] = [], ids = Set<String>()
        for item in items {
            guard let id = item.trimmedString, !id.isEmpty else {
                throw ToolFailureError("Use a job-<uuid> from the receipt.", argumentPath: path, accepted: accepted, effects: .none)
            }
            let job = try namedJob(id, agent: input["agent"]?.stringValue, in: jobs, tool: "agent_read", audience: audience, dataRoot: dataRoot)
            guard ids.insert(job.id).inserted else { continue }
            guard job.id != session, job.session != session else {
                throw ToolFailureError("A line cannot wait on itself.", argumentPath: path, effects: .none)
            }
            guard WorkConversation.gave(job, in: session) else {
                throw ToolFailureError("Wait for \(id) in the conversation that gave it out.", argumentPath: path, effects: .none)
            }
            if let attempt = input["attempt"]?.nonblankString, attempt != job.attempt?.id {
                return try untouched(job, "That attempt changed. I did not wait.", turn: turn, dataRoot: dataRoot)
            }
            named.append(job)
        }
        let targets = named
        let result = try await TurnEngine.untilStopped(ChatCancelFlag.stop(on: turn)) {
            try await listen(targets, seconds: asked?.seconds, session: session, dataRoot: dataRoot)
        }
        try Task.checkCancellation()
        let told: JSONValue
        if single, let job = result.selected.first {
            if result.changed.contains(job.id) {
                return try untouched(job, "The attempt changed while I waited.", turn: turn, dataRoot: dataRoot)
            }
            var entry = view(job, jobs: .success(result.jobs), dataRoot: dataRoot, reading: turn, whole: true)
            await spent(job, reading: turn, into: &entry, dataRoot: dataRoot)
            if job.isOwn, job.state.isTerminal, entry.report?.truncated != true, let invocation = turn.invocationID {
                turn[ReadWhole.self]?.note([(job.id, job.returnOnce)], invocation: invocation)
            }
            told = try entry.answer(status: "read", ["wait_detail": .string(result.reason)])
        } else {
            told = try await awaited(result, turn: turn, dataRoot: dataRoot)
        }
        for job in result.selected { job.observed(by: turn) }
        return asked?.telling(told) ?? told
    }

    private struct Reading: Sendable {
        let jobs: [AgentJob]
        let selected: [AgentJob]
        let flying: Set<String>
        let changed: Set<String>
        let reason: String
    }

    private static func listen(_ named: [AgentJob], seconds: Int?, session: String, dataRoot: URL) async throws -> Reading {
        let flights = AgentJobFlights.shared, wait = UUID()
        let (changes, signal) = AsyncStream.makeStream(of: AgentJobFlights.Change.self)
        ChatTurnSteering.Speech.waiting(session, on: Set(named.map(\.id)), id: wait, root: dataRoot)
        defer { ChatTurnSteering.Speech.finishedWaiting(wait, root: dataRoot) }
        await flights.listen(wait, to: named.map(\.id), dataRoot: dataRoot, landed: signal)
        let arrivals = await ChatTurnSteering.shared.arrivals(sessionId: session)
        let user = Task {
            for await offer in arrivals where offer.blocksUnstarted { signal.yield(.user); break }
        }
        let timer = seconds.map { seconds in Task {
            try await Task.sleep(for: .seconds(seconds))
            signal.yield(.elapsed)
        } }
        defer { timer?.cancel(); user.cancel() }
        do {
            for await change in changes {
                try Task.checkCancellation()
                var flying = await flights.flying(wait)
                let jobs = try AgentJobStore(dataRoot: dataRoot).jobs()
                let indices = named.count > 1 ? Dictionary(uniqueKeysWithValues: jobs.indices.map { (jobs[$0].id, $0) }) : nil
                var changed = Set<String>()
                let selected = try named.map { original in
                    let index = if let indices { indices[original.id] } else { jobs.firstIndex { $0.id == original.id } }
                    guard let job = index.map({ jobs[$0] }), job.contact == original.contact,
                          WorkConversation.gave(job, in: session), job.session != session else {
                        throw ToolFailureError("Job \(original.id) or its attempt changed or disappeared. Read it again.", effects: .none)
                    }
                    if job.attempt?.id != original.attempt?.id || job.continued != original.continued || job.retaken != original.retaken {
                        changed.insert(job.id)
                    }
                    if job.isContinuing { flying.insert(job.id) }
                    return job
                }
                let pairs = zip(selected, named)
                let reason: String
                if !changed.isEmpty { reason = "Attempt changed." }
                else if let ended = selected.first(where: { $0.state.isTerminal }) {
                    reason = ended.endingUnknown ? ended.label : "Job ended."
                } else if selected.contains(where: { $0.state == .needsYou && !$0.isContinuing }) { reason = "Answer needed." }
                else if let (gap, _) = pairs.first(where: { job, original in
                    job.attempt?.sight != nil && job.attempt?.sight != original.attempt?.sight
                }) { reason = gap.label }
                else if let (said, _) = pairs.first(where: { job, original in
                    job.turnSaid && original.returnOnce != job.returnOnce
                }) { reason = "Its turn ended. " + said.label + "." }
                else if let missing = selected.first(where: { !flying.contains($0.id) }) {
                    reason = missing.following ?? "No active watch here."
                } else {
                    switch change {
                    case .job: continue
                    case .gap(let id): reason = selected.first { $0.id == id }?.following ?? "Confirmation was interrupted."
                    case .user: reason = "The user spoke."
                    case .elapsed: reason = "Wait elapsed."
                    }
                }
                await flights.leave(wait)
                return Reading(jobs: jobs, selected: selected, flying: flying, changed: changed, reason: reason)
            }
            throw CancellationError()
        } catch {
            await flights.leave(wait)
            throw error
        }
    }

    private static func awaited(_ result: Reading, turn: Turn, dataRoot: URL) async throws -> JSONValue {
        var answer = JobsAwaited(), ended: [AgentJob] = [], working: [String] = []
        var peers: [(AgentJob, JobEntry)] = [], waiting: [JobEntry] = [], moving: [JobEntry] = [], unavailable: [JobEntry] = []
        answer.waitDetail = result.reason
        for job in result.selected {
            if result.changed.contains(job.id) {
                var row = JobEntry(job)
                row.why = "Attempt changed. Read the current job."
                row.readWith = job.readWith
                unavailable.append(row)
                continue
            }
            if job.isOwn, job.state.isTerminal { ended.append(job); continue }
            var row = job.isOwn ? JobEntry(job) : view(job, jobs: .success(result.jobs), dataRoot: dataRoot, reading: turn, whole: true)
            if job.state.isTerminal {
                peers.append((job, row))
            } else if job.state == .needsYou && !job.isContinuing {
                if job.isOwn { row.needs = job.request.map { .init(title: $0.title, how: $0.how) } }
                waiting.append(row)
            } else if result.flying.contains(job.id) {
                moving.append(row)
                working.append(job.id)
            } else {
                row.why = job.following ?? "No active watch here."
                unavailable.append(row)
            }
        }
        if !working.isEmpty { answer.awaitWith = awaiting(working) }
        if !moving.isEmpty { answer.working = moving }
        if !waiting.isEmpty { answer.waiting = waiting }
        if !unavailable.isEmpty { answer.unavailable = unavailable }
        if !ended.isEmpty {
            var lines = answer
            lines.working = lines.working?.filter { $0.agent == nil }
            lines.waiting = lines.waiting?.filter { $0.agent == nil }
            lines.unavailable = lines.unavailable?.filter { $0.agent == nil }
            guard let receipt = try Self.receipt(ended, beside: lines, reading: turn, dataRoot: dataRoot) else {
                throw ToolFailureError("Read await_jobs in smaller groups. No answer was marked received.",
                    argumentPath: "await_jobs", effects: .none, code: "receipt_too_large", status: .refused, recovery: .correctArguments)
            }
            answer.ended = receipt.rows
            if let invocation = turn.invocationID {
                turn[ReadWhole.self]?.note(receipt.whole.map { (id: $0.id, once: $0.returnOnce) }, invocation: invocation)
            }
        }
        var shared = Set<String>()
        for (job, entry) in peers {
            var row = entry
            await spent(job, reading: turn, into: &row, dataRoot: dataRoot, excluding: shared)
            if let usage = row.shared { shared.formUnion(usage.keys) }
            answer.ended.append(row)
        }
        if turn.untrustedSteering { answer.withholdSpend() }
        return try answer.answer(status: "read")
    }

    final class ReadWhole: NativeAgentCore.TurnPart, Sendable {
        static let unset: ReadWhole? = nil
        private let noted = Mutex([String: [String: String]]())

        init(turn: inout Turn) { turn[Self.self] = self }

        func note(_ endings: [(id: String, once: String)], invocation: String) {
            guard !endings.isEmpty else { return }
            noted.withLock { noted in
                for ending in endings { noted[invocation, default: [:]][ending.id] = ending.once }
            }
        }

        func take(_ invocation: String) -> [String: String] { noted.withLock { $0.removeValue(forKey: invocation) ?? [:] } }
    }

    static func received(_ turn: Turn, invocation: String, kept: Bool, session: String, surface: String, dataRoot: URL) {
        guard let endings = turn[ReadWhole.self]?.take(invocation), !endings.isEmpty, kept else { return }
        let steer = PeerDataTaint.carried(turn: turn, surface: surface)
        guard steer.sources.isEmpty, steer.elevated.isEmpty else { return }
        do {
            try AgentJobStore(dataRoot: dataRoot).receive(endings, in: session)
        } catch {
            ModuleLog.app("[agent jobs] A kept read of ended lines was not recorded; their returns arrive as usual: %@", error.localizedDescription)
        }
    }
}
