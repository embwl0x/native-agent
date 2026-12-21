import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import MindCore
import Synchronization
// Blueprint: | `AgentJobs+Await.swift` | Await own lines, reserve each read_with, fit whole answers before next steps and mark only answers kept whole as received |

extension AgentJobs {
    static let answerFields: Set<String> = ["as", "detail", "report", "value", "value_error", "check", "deliverables"]
    static let receiptRoom = 7_000

    package static func awaitEnd(_ given: JSONValue, input: [String: JSONValue], turn: Turn, session: String, dataRoot: URL) async throws -> JSONValue {
        let accepted = "app {action:\"agent.read\",args:{await_jobs:[\"<job id>\"]}}"
        let conflicting = input.filter { key, value in
            key != "await_jobs" && key != "wait_seconds" && key != "session_id" && !key.hasPrefix("__") && value != .null && value.stringValue?.trimmingCharacters(in: .whitespaces) != ""
        }.keys.sorted()
        guard conflicting.isEmpty else {
            throw ToolFailureError("await_jobs reads only the lines it names; \(conflicting.joined(separator: ", ")) belongs in a read of its own. Nothing was read.",
                argumentPath: conflicting[0], accepted: accepted, effects: .none)
        }
        guard case .array(let items) = given, !items.isEmpty else {
            throw ToolFailureError("await_jobs is a list of job ids from agent.job. Nothing was read.", argumentPath: "await_jobs",
                accepted: accepted, effects: .none)
        }
        let bound: Int?
        switch input["wait_seconds"] {
        case nil, .null?: bound = nil
        case .int(let seconds)? where (1...300).contains(seconds): bound = Int(seconds)
        default:
            throw ToolFailureError("wait_seconds must be an integer from 1 to 300. Nothing was read.", argumentPath: "wait_seconds",
                accepted: "app {action:\"agent.read\",args:{await_jobs:[\"<job id>\"],wait_seconds:60}}", effects: .none)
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
        let timer = bound.map { seconds in Task { try? await Task.sleep(for: .seconds(seconds)); landed.finish() } }
        defer { timer?.cancel() }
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
        var answers: [[String: JSONValue]] = ended.map {
            ["job": .string($0.id), "state": .string($0.state.rawValue), "read_with": $0.readWith]
        }
        fields["ended"] = .array(answers.map(JSONValue.object))
        var room = receiptRoom - (try JSONValue.object(fields).serialize(pretty: false).count)
        guard room >= 0 else {
            throw ToolFailureError("These lines cannot all be named in one receipt. Read await_jobs in smaller groups. No answer was marked received.",
                argumentPath: "await_jobs", accepted: accepted, effects: .none, code: "receipt_too_large", status: .refused, recovery: .correctArguments)
        }
        func fit(_ part: [String: JSONValue], at index: Int) throws -> Bool {
            let cost = try JSONValue.object(part).serialize(pretty: false).count
            guard cost <= room else { return false }
            answers[index].merge(part) { _, value in value }
            room -= cost
            return true
        }
        var returned: [AgentJob] = []
        var steps: [(Int, String, JSONValue)] = []
        for (index, job) in ended.enumerated() {
            let receipt = view(job, jobs: nil, dataRoot: dataRoot, reading: turn, whole: true)
            let evidence = receipt.filter { answerFields.contains($0.key) }
            guard !evidence.isEmpty, try fit(evidence, at: index) else { continue }
            if receipt["report"]?.objectValue?["truncated"] != .bool(true) {
                returned.append(job)
                if let accept = receipt["accept_with"] { steps.append((index, "accept_with", accept)) }
                else if let judgment = job.judgment { steps.append((index, "judgment", .string(judgment))) }
            }
            if let next = receipt["continue_with"] { steps.append((index, "continue_with", next)) }
        }
        for (index, key, value) in steps { _ = try fit([key: value], at: index) }
        fields["ended"] = .array(answers.map(JSONValue.object))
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
