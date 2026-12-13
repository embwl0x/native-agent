import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import Synchronization
// Blueprint: | `AgentJobs+Await.swift` | Hold a read on the agent's own lines until one's flight lands with its line ended; return each ended line's answer and evidence while the whole result fits its receipt, the rest behind their read_with; a turn's kept read marks the lines it returned whole received. |

extension AgentJobs {
    static let answerFields: Set<String> = ["job", "state", "as", "detail", "report", "value", "value_error", "check", "deliverables", "read_with", "continue_with"]
    static let receiptRoom = 7_000

    package static func awaitEnd(_ given: JSONValue, input: [String: JSONValue], turn: Turn, session: String, dataRoot: URL) async throws -> JSONValue {
        let accepted = "app {action:\"agent.read\",args:{await_jobs:[\"<job id>\"]}}"
        let conflicting = input.filter { key, value in
            key != "await_jobs" && key != "session_id" && !key.hasPrefix("__") && value != .null && value.stringValue?.trimmingCharacters(in: .whitespaces) != ""
        }.keys.sorted()
        guard conflicting.isEmpty else {
            throw ToolFailureError("await_jobs reads only the lines it names; \(conflicting.joined(separator: ", ")) belongs in a read of its own. Nothing was read.",
                argumentPath: conflicting[0], accepted: accepted, effects: .none)
        }
        guard case .array(let items) = given, !items.isEmpty else {
            throw ToolFailureError("await_jobs is a list of job ids from agent.job. Nothing was read.", argumentPath: "await_jobs",
                accepted: accepted, effects: .none)
        }
        var named: [String] = []
        for item in items {
            guard let id = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), AgentJob.isID(id) else {
                throw ToolFailureError("await_jobs holds job ids from agent.job, each job-<uuid>. Nothing was read.", argumentPath: "await_jobs",
                    accepted: accepted, effects: .none)
            }
            if !named.contains(id) { named.append(id) }
        }
        let store = AgentJobStore(dataRoot: dataRoot)
        var jobs = try store.jobs()
        for id in named {
            guard let job = jobs.first(where: { $0.id == id }) else {
                throw ToolFailureError("No job is called \(id). Nothing was read.", argumentPath: "await_jobs", effects: .none)
            }
            let refusal: String? = job.id == session || job.session == session
                ? "\(id) is this line itself; a line cannot wait on its own end."
                : !job.isOwn ? "\(id) went to \(job.name); await_jobs waits only on your own lines. Read it with agent.read and job."
                : job.commission.session != session ? "\(id) was started from another conversation; await_jobs waits only on lines this conversation started."
                : nil
            if let refusal { throw ToolFailureError(refusal + " Nothing was read.", argumentPath: "await_jobs", effects: .none) }
        }
        let flights = AgentJobFlights.shared
        let wait = UUID()
        let (landings, landed) = AsyncStream.makeStream(of: String.self)
        let flying = await flights.listen(wait, to: named, dataRoot: dataRoot, landed: landed)
        var gone = Set(named.filter { !flying.contains($0) })
        let read: Result<[AgentJob], Error>
        do {
            jobs = try store.jobs()
            if !jobs.contains(where: { named.contains($0.id) && $0.state.isTerminal }) {
                for await id in landings {
                    jobs = try store.jobs()
                    if jobs.contains(where: { named.contains($0.id) && $0.state.isTerminal }) { break }
                    gone.insert(id)
                }
            }
            read = .success(jobs)
        } catch { read = .failure(error) }
        await flights.leave(wait)
        jobs = try read.get()
        let ended = named.compactMap { id in jobs.first { $0.id == id && $0.state.isTerminal } }
        let open = named.compactMap { id in jobs.first { $0.id == id && !$0.state.isTerminal } }
        let working = open.filter { !gone.contains($0.id) }, unavailable = open.filter { gone.contains($0.id) }
        if ended.isEmpty, !working.isEmpty, Task.isCancelled { throw CancellationError() }
        var fields: [String: JSONValue] = ["status": .string("read")]
        if !working.isEmpty {
            fields["working"] = .array(working.map { .object(["job": .string($0.id), "state": .string($0.state.rawValue)]) })
            fields["await_with"] = .object(["action": .string("agent.read"),
                "args": .object(["await_jobs": .array(working.map { .string($0.id) })])])
        }
        if !unavailable.isEmpty {
            fields["unavailable"] = .array(unavailable.map { job -> JSONValue in
                var row: [String: JSONValue] = ["job": .string(job.id), "state": .string(job.state.rawValue),
                    "why": .string("Nothing in this app is running it now, and it has not ended.")]
                if let detail = job.detail { row["detail"] = .string(detail) }
                return .object(row)
            })
        }
        func size(_ answers: [JSONValue]) -> Int {
            var whole = fields
            whole["ended"] = .array(answers)
            return (try? JSONValue.object(whole).serialize(pretty: false))?.count ?? .max
        }
        var answers: [JSONValue] = [], returned: [AgentJob] = []
        for job in ended {
            let answer = view(job, jobs: .success(jobs), dataRoot: dataRoot, reading: turn, whole: true).filter { answerFields.contains($0.key) }
            guard size(answers + [.object(answer)]) <= receiptRoom else {
                answers.append(.object(["job": .string(job.id), "state": .string(job.state.rawValue), "read_with": answer["read_with"] ?? .null,
                    "detail": .string("Its answer does not fit in this read; read_with reads it whole, and its return still comes.")]))
                continue
            }
            answers.append(.object(answer))
            if answer["report"]?.objectValue?["truncated"] != .bool(true) { returned.append(job) }
        }
        fields["ended"] = .array(answers)
        if let invocation = turn.invocationID {
            turn[ReadWhole.self]?.note(returned.map { (id: $0.id, once: $0.returnOnce) }, invocation: invocation)
        }
        return .object(fields)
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
        let store = AgentJobStore(dataRoot: dataRoot)
        do {
            for (id, once) in endings.sorted(by: { $0.key < $1.key }) {
                try store.update(id) { job in
                    guard job.isOwn, job.state.isTerminal, job.returnOnce == once, job.commission.session == session, job.receivedIn == nil else { return }
                    job.receivedIn = session
                }
            }
        } catch {
            ModuleLog.app("[agent jobs] A kept read of ended lines was not recorded; their returns arrive as usual: %@", error.localizedDescription)
        }
    }
}
