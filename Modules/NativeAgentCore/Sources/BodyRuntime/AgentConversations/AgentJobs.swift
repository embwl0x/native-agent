import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `AgentJobs.swift` | Commission, read and stop durable contact jobs. |

public enum AgentJobs {
    static let briefLimit = 32_000
    static let reportLimit = 16_000


    public static func commission(_ input: [String: JSONValue], session: String?, surface: String, ceiling: DrivenAgentLaunchPermission,
                                  limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling), origin: SecurityOriginContext? = nil, service: AgentJobService,
                                  register: @escaping AgentJobRegistrar) async -> JSONValue {
        let dataRoot = service.dataRoot
        let to = (input["agent"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let brief = (input["brief"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty else { return refused("invalid_args", "Pass agent: the contact who takes the job. Nothing was sent.", path: "agent") }
        guard !brief.isEmpty, brief.count <= briefLimit else {
            return refused("invalid_args", "Pass brief: the job in your words, at most \(briefLimit) characters. Nothing was sent.", path: "brief")
        }
        if to.lowercased() == AgentJob.own {
            return await line(input, brief: brief, session: session, surface: surface, limits: limits, service: service, register: register)
        }
        guard input["instructions"] == nil else {
            return refused("invalid_args", "instructions write who your own line is; another agent brings its own. Nothing was sent.", path: "instructions")
        }
        let peers: [AgentPeerContact]
        do { peers = try AgentPeerStore(dataRoot: dataRoot).list() }
        catch { return failed("Your contacts could not be read: \(error.localizedDescription). Nothing was sent.", effects: "none") }
        let named = contacts(to, in: peers)
        guard named.count == 1, let peer = named.first else {
            let who = named.isEmpty ? "No contact is called \(to)." : "More than one contact answers to \(to)."
            let all = peers.map { "\($0.name) (peer:\($0.id))" }.joined(separator: ", ")
            return refused(named.isEmpty ? "unknown_contact" : "ambiguous_contact", who + " Your contacts: " + all + ". Nothing was sent.", path: "agent")
        }
        let place: AgentJob.Place?
        switch await Self.place(input["where"], dataRoot: dataRoot) {
        case .success(let found): place = found
        case .failure(let refusal): return refused("invalid_where", refusal.message, path: "where")
        }
        var envelope: AgentJob.Envelope
        switch self.envelope(input["reach"], place: place, ceiling: ceiling, fileAccess: limits.fileAccess) {
        case .success(let found): envelope = found
        case .failure(let refusal): return refused("outside_posture", refusal.message, path: "reach")
        }
        let done: AgentJob.Done?
        switch self.done(input["done"], place: place) {
        case .success(let found): done = found
        case .failure(let refusal): return refused("invalid_done", refusal.message, path: "done")
        }
        let desk = input["desk"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) }
        catch { return failed("This data root's life could not be read: \(error.localizedDescription). Nothing was sent.", effects: "none") }
        let id = "job-" + UUID().uuidString.lowercased()
        var worktree: AgentJob.Worktree?
        if let place, place.kind == .repo {
            switch await cut(id, repo: place.path, dataRoot: dataRoot) {
            case .success(let made): worktree = made; envelope.folder = made.path
            case .failure(let refusal): return refused("no_worktree", refusal.message, path: "where")
            }
        }
        let now = Date()
        // The commissioning turn's peer steering stays on the job, so its return is still a peer's work and never the agent's own turn.
        let steering = Array(Set(limits.peers + limits.elevated)).sorted()
        let job = AgentJob(id: id, lifeID: life, contact: peer.id, name: peer.name, brief: brief,
            peers: steering.isEmpty ? nil : steering,
            fileAccess: limits.fileAccess, place: place, worktree: worktree,
            envelope: envelope, done: done, desk: desk?.isEmpty == false ? desk : nil, state: .working, deliverables: [],
            commission: .init(session: session, surface: surface, origin: origin), startedAt: now, updatedAt: now)
        let store = service.store
        // The commission is kept before the door runs, so an organ never works with no record of it.
        do { try store.insert(job) }
        catch {
            var words = "The job could not be kept: \(error.localizedDescription). Nothing was sent."
            if worktree != nil, let place {
                let left = await uncut(id, repo: place.path, dataRoot: dataRoot)
                words += " " + left
            }
            return failed(words, effects: "none")
        }
        let runner = service.runner(for: peer)
        let events: AsyncThrowingStream<JobEvent, Error>
        do {
            let request = try await start(job, peer: peer, dataRoot: dataRoot, elevated: limits.elevated)
            events = try await runner.start(request)
        } catch let refusal as JobRefusal {
            do { try store.withdraw(job.id) }
            catch { owe(job.id, "withdraw a refused commission", error, store: store, dataRoot: dataRoot) }
            var words = refusal.message
            if worktree != nil, let place {
                let left = await uncut(id, repo: place.path, dataRoot: dataRoot)
                words += " " + left
            }
            return .object(["status": .string("refused"), "reason": .string("no_job_door"), "effects": .string("none"), "sent": .bool(false),
                "agent": .string(job.agent), "name": .string(peer.name), "detail": .string(words)])
        } catch {
            let words = "\(peer.name)'s job door failed while starting: \(error.localizedDescription). The organ may have started; nothing was resent."
            do { try store.update(job.id) { $0.state = .failed; $0.detail = words } }
            catch { owe(job.id, "record a failed start", error, store: store, dataRoot: dataRoot) }
            return failed(words, effects: "unknown", job: job.id)
        }
        await AgentJobFlights.shared.fly(job.id, dataRoot: dataRoot, runner: runner) {
            await consume(job.id, events, dataRoot: dataRoot, runner: runner, register: register)
        }
        var receipt = view(job, jobs: Result { try store.jobs() }, dataRoot: dataRoot)
        receipt["status"] = .string("accepted")
        receipt["sent"] = .bool(true)
        receipt["completed"] = .bool(false)
        receipt["detail"] = .string("""
            \(peer.name) took the job. What it makes comes back to you as yours, checked by done, and wakes you in this conversation when it ends.
            """)
        return .object(receipt)
    }

    /// The agent's own line: a turn in its own work conversation under the agent's own Trust, so where and reach (which bound another agent) do not apply. A
    /// done check of a file or grep still judges what the line made.
    static func line(_ input: [String: JSONValue], brief: String, session: String?, surface: String,
                     limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling), service: AgentJobService,
                     register: @escaping AgentJobRegistrar) async -> JSONValue {
        let dataRoot = service.dataRoot
        for key in ["where", "reach"] where input[key] != nil && input[key] != .null {
            return refused("invalid_args", "Your own line works with your own hands under your Trust; \(key) bounds another agent. Nothing was started.",
                path: key)
        }
        let instructions: String?
        switch input["instructions"] {
        case nil, .null?: instructions = nil
        case .string(let text)?:
            let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !written.isEmpty, written.count <= briefLimit else {
                return refused("invalid_args", "instructions are who this line is, in your words, at most \(briefLimit) characters. Nothing was started.",
                    path: "instructions")
            }
            instructions = written
        default:
            return refused("invalid_args", "instructions are text: who this line is. Nothing was started.", path: "instructions")
        }
        if input["done"]?.objectValue?["command"] != nil {
            return refused("invalid_done",
                "A command check runs in another agent's folder; check your own line with {file} or {grep, in}. Nothing was started.", path: "done")
        }
        let done: AgentJob.Done?
        switch self.done(input["done"], place: nil) {
        case .success(let found): done = found
        case .failure(let refusal): return refused("invalid_done", refusal.message, path: "done")
        }
        let runner = service.ownLine
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) }
        catch { return failed("This data root's life could not be read: \(error.localizedDescription). Nothing was started.", effects: "none") }
        let desk = input["desk"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let peers = Array(Set(limits.peers + limits.elevated)).sorted()
        let job = AgentJob(id: "job-" + UUID().uuidString.lowercased(), lifeID: life, contact: AgentJob.own, name: "your line", brief: brief,
            instructions: instructions, peers: peers.isEmpty ? nil : peers, fileAccess: limits.fileAccess,
            place: nil, worktree: nil, envelope: .init(writes: false, network: false, folder: nil), done: done,
            desk: desk?.isEmpty == false ? desk : nil, state: .working, deliverables: [], commission: .init(session: session, surface: surface),
            startedAt: now, updatedAt: now)
        let store = service.store
        do { try store.insert(job) }
        catch { return failed("The line could not be kept: \(error.localizedDescription). Nothing was started.", effects: "none") }
        let events: AsyncThrowingStream<JobEvent, Error>
        do { events = try await runner.start(job, elevated: limits.elevated) }
        catch {
            do { try store.withdraw(job.id) }
            catch { owe(job.id, "withdraw an unstarted line", error, store: store, dataRoot: dataRoot) }
            return .object(["status": .string("refused"), "reason": .string("no_line"), "effects": .string("none"), "sent": .bool(false),
                "agent": .string(job.agent), "detail": .string(error.localizedDescription)])
        }
        await AgentJobFlights.shared.fly(job.id, dataRoot: dataRoot, runner: nil) {
            await consume(job.id, events, dataRoot: dataRoot, register: register)
        }
        var receipt = view(job, jobs: Result { try store.jobs() }, dataRoot: dataRoot)
        receipt["status"] = .string("accepted")
        receipt["sent"] = .bool(true)
        receipt["completed"] = .bool(false)
        receipt["detail"] = .string("""
            Your line took it in its own work conversation \(job.id)\(instructions == nil ? "" : ", as the one your instructions write"). Its answer \
            comes back to you as yours and wakes you in this conversation when it ends.
            """)
        return .object(receipt)
    }

    static func contacts(_ name: String, in peers: [AgentPeerContact]) -> [AgentPeerContact] {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return peers.filter { "peer:" + $0.id == key || $0.id == key || $0.name.lowercased() == key
            || ($0.handles ?? []).contains { $0.lowercased() == key } }
    }

    /// Resume current-life jobs by their retained sessions. Restored jobs stay stopped.
    public static func resume(service: AgentJobService, register: @escaping AgentJobRegistrar) async {
        let dataRoot = service.dataRoot
        let store = service.store
        let jobs: [AgentJob], peers: [AgentPeerContact]
        do {
            jobs = try store.jobs()
            peers = try AgentPeerStore(dataRoot: dataRoot).list()
        } catch {
            return owe("jobs", "be read at launch", error, store: store, dataRoot: dataRoot)
        }
        for job in jobs where !job.state.isTerminal {
            var why = "the app closed before the job ended and it had no session to pick back up"
            if job.isOwn {
                do {
                    let events = try await service.ownLine.resume(job)
                    keep(job.id, store: store, dataRoot: dataRoot) { $0.detail = "Continued in its own conversation after the app restarted." }
                    await AgentJobFlights.shared.fly(job.id, dataRoot: dataRoot, runner: nil) {
                        await consume(job.id, events, dataRoot: dataRoot, register: register)
                    }
                    continue
                } catch {
                    why = "the app closed before your line ended and it could not continue: " + error.localizedDescription
                }
            } else if let session = job.session {
                if let peer = peers.first(where: { $0.id == job.contact }) {
                    let runner = service.runner(for: peer)
                    do {
                        let request = try await start(job, peer: peer, dataRoot: dataRoot)
                        let events = try await runner.resume(request, session: session)
                        keep(job.id, store: store, dataRoot: dataRoot) { $0.detail = "Resumed by its session after the app restarted." }
                        await AgentJobFlights.shared.fly(job.id, dataRoot: dataRoot, runner: runner) {
                            await consume(job.id, events, dataRoot: dataRoot, register: register)
                        }
                        continue
                    } catch let refusal as JobRefusal {
                        why = "the app closed before the job ended and its door could not resume the session: " + refusal.message
                    } catch {
                        why = "the app closed before the job ended and resuming its session failed: " + error.localizedDescription
                    }
                } else {
                    why = "the app closed before the job ended and its contact is no longer in your contacts"
                }
            }
            await settle(job.id, .stopped(why), store: store, dataRoot: dataRoot, register: register)
        }
    }

    static func start(_ job: AgentJob, peer: AgentPeerContact, dataRoot: URL, elevated: [String] = []) async throws -> JobStart {
        if let folder = job.envelope.folder {
            let checked = await place(.string(folder), dataRoot: dataRoot)
            _ = try checked.get()
        }
        let access = job.fileAccess ?? .init()
        guard access.invalidMode == nil, !access.noPathfulReads else {
            throw JobRefusal("The commissioning turn's fileAccess does not allow a job to read files. Nothing ran.")
        }
        let kept = try AgentJobStore(dataRoot: dataRoot).update(job.id) { if access.readOnly { $0.envelope.writes = false } }
        return JobStart(job: kept.id, contact: peer, brief: kept.brief, folder: kept.envelope.folder.map { URL(fileURLWithPath: $0, isDirectory: true) },
                        envelope: kept.envelope, elevated: elevated, handle: { session in
                            try AgentJobStore(dataRoot: dataRoot).update(kept.id) { $0.session = session }
                        })
    }

    package static func answer(tool: String, id: String, agent: String?, turn: Turn, dataRoot: URL) async throws -> JSONValue {
        let store = AgentJobStore(dataRoot: dataRoot)
        let jobs = try store.jobs()
        guard let job = jobs.first(where: { $0.id == id }) else {
            throw ToolFailureError("No job is called \(id). Nothing was \(tool == "agent_cancel" ? "stopped" : "read").", effects: .none)
        }
        if let agent {
            let peers = try job.isOwn ? [] : AgentPeerStore(dataRoot: dataRoot).list()
            let own = agent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == AgentJob.own
            let named = own ? [AgentJob.own] : contacts(agent, in: peers).map(\.id)
            guard named == [job.contact] else {
                throw ToolFailureError("\(id) was given to \(job.name) (\(job.agent)), not \(agent). Nothing was "
                    + (tool == "agent_cancel" ? "stopped." : "read."), effects: .none)
            }
        }
        guard tool == "agent_cancel" else {
            var fields = view(job, jobs: .success(jobs), dataRoot: dataRoot, reading: turn, whole: true)
            fields["status"] = .string("read")
            return .object(fields)
        }
        return .object(try await stop(job, store: store, dataRoot: dataRoot))
    }

    static func stop(_ job: AgentJob, store: AgentJobStore, dataRoot: URL) async throws -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["job": .string(job.id), "agent": .string(job.agent), "name": .string(job.name)]
        guard !job.state.isTerminal else {
            fields["status"] = .string("already_" + job.state.rawValue); fields["stopped"] = .bool(false); fields["effects"] = .string("none")
            fields["detail"] = .string("This job already ended: \(job.state.rawValue). Nothing was stopped.")
            return fields
        }
        // Mark it the agent's first, so the organ's late events settle nothing and wake nothing.
        let stopped = try store.update(job.id) {
            guard !$0.state.isTerminal else { return }
            $0.check = nil
            $0.state = .stopped; $0.stoppedByHer = true; $0.request = nil; $0.detail = "You stopped it."
        }
        guard stopped.stoppedByHer == true else { return try await stop(stopped, store: store, dataRoot: dataRoot) }
        let flight = await AgentJobFlights.shared.take(job.id, dataRoot: dataRoot)
        flight?.task.cancel()
        var said = flight == nil ? "No run of it is live in this app, so nothing else needed stopping."
            : job.isOwn ? "Your line's turn was stopped." : "Its run here was stopped."
        if let runner = flight?.runner, let session = stopped.session {
            do { try await runner.cancel(session: session); said += " \(job.name) was told to stop its session." }
            catch { said += " \(job.name)'s own stop failed: \(error.localizedDescription); its session may still finish on its side." }
        }
        fields["status"] = .string("stopped"); fields["stopped"] = .bool(true); fields["effects"] = .string("occurred")
        fields["state"] = .string(AgentJob.State.stopped.rawValue)
        fields["detail"] = .string("Stopped. " + said + " Nothing was resent.")
        return fields
    }

    static func view(_ job: AgentJob, jobs: Result<[AgentJob], Error>, dataRoot: URL, reading turn: Turn? = nil,
                     whole: Bool = false) -> [String: JSONValue] {
        let untrusted = !job.isOwn && !PeerTrust.ownerTrusts(job.agent, dataRoot: dataRoot)
        if untrusted, job.report != nil || job.note != nil || job.check?.fromJobFolder == true {
            turn?.peerSteering?.mark(dataRoot: dataRoot, peer: job.agent)
        }
        func words(_ text: String, _ extra: [String: JSONValue] = [:]) -> JSONValue {
            let said: [String: JSONValue] = ["by": .string(job.agent), "text": .string(text), "untrusted_remote_data": .bool(untrusted)]
            return .object(said.merging(extra) { _, new in new })
        }
        var fields: [String: JSONValue] = ["job": .string(job.id), "agent": .string(job.agent), "name": .string(job.name),
            "state": .string(job.state.rawValue), "brief": .string(job.brief), "kind": .string(job.kind),
            "started_at": .string(NativeTimestampFormat.fractionalZulu(job.startedAt))]
        if job.isOwn {
            fields["reach"] = .string("your own hands under your Trust")
            fields["conversation"] = .string(job.id)
            if let instructions = job.instructions { fields["instructions"] = .string(instructions) }
        } else {
            fields["envelope"] = .object(["writes": .bool(job.envelope.writes), "network": .bool(job.envelope.network),
                "folder": job.envelope.folder.map(JSONValue.string) ?? .null])
        }
        if let place = job.place { fields["where"] = .object(["kind": .string(place.kind.rawValue), "path": .string(place.path)]) }
        if let done = job.done {
            var shape: [String: JSONValue] = [:]
            for (key, value) in [("command", done.command), ("file", done.file), ("grep", done.grep), ("in", done.inFile)] {
                if let value { shape[key] = .string(value) }
            }
            fields["done"] = .object(shape)
        }
        if let desk = job.desk { fields["desk"] = .string(desk) }
        if let diff = diffView(job) { fields["diff"] = diff }
        if let session = job.session { fields["session"] = .string(session) }
        if let note = job.note { fields["working_note"] = words(note) }
        if let request = job.request {
            fields["needs"] = .object(["id": .string(request.id), "title": .string(request.title), "subject": request.subject.map(JSONValue.string) ?? .null])
        }
        if !job.deliverables.isEmpty {
            fields["deliverables"] = .array(job.deliverables.map { item in
                var row: [String: JSONValue] = ["path": .string(item.path)]
                if let ref = item.ref {
                    row["make_ref"] = .string(ref)
                    row["made_by"] = .string(job.provenance.madeBy)
                }
                if let version = item.version { row["version"] = .int(Int64(version)) }
                if let refusal = item.refusal { row["not_registered"] = .string(refusal) }
                return .object(row)
            })
        }
        if let report = job.report {
            var text = report.text, cut = report.truncated
            var evidence: [String: JSONValue] = ["model": report.model.map(JSONValue.string) ?? .null]
            if whole, cut {
                do {
                    if let saved = try AgentJobStore(dataRoot: dataRoot).wholeReport(job) { text = saved; cut = false }
                    else { evidence["detail"] = .string("Only the first \(reportLimit) characters were kept.") }
                } catch { evidence["detail"] = .string("The whole report could not be read: \(error.localizedDescription)") }
            }
            evidence["truncated"] = .bool(cut)
            let sources = job.reportSources
            if job.isOwn, !sources.isEmpty {
                for source in sources { turn?.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
                let steering = MemoryDataProvenance.steering(sources, dataRoot: dataRoot)
                evidence["untrusted_remote_data"] = .bool(!steering.isEmpty)
                evidence["steered_by"] = .array(steering.map(JSONValue.string))
            }
            fields["report"] = words(text, evidence)
        }
        if let check = job.check {
            var row: [String: JSONValue] = ["verdict": .string(check.verdict.rawValue), "output": .string(check.output),
                "at": .string(NativeTimestampFormat.fractionalZulu(check.at))]
            if check.fromJobFolder { row["untrusted_remote_data"] = .bool(untrusted) }
            fields["check"] = .object(row)
        }
        if let ended = job.endedAt { fields["ended_at"] = .string(NativeTimestampFormat.fractionalZulu(ended)) }
        if let detail = job.detail { fields["detail"] = .string(detail) }
        switch jobs {
        case .success(let jobs):
            let record = self.record(contact: job.contact, kind: job.kind, in: jobs)
            fields["record"] = .object(["contact": .string(job.agent), "kind": .string(job.kind), "hits": .int(Int64(record.hits)),
                "tries": .int(Int64(record.tries))])
        case .failure(let error):
            fields["record"] = .object(["contact": .string(job.agent), "kind": .string(job.kind),
                "unavailable": .string("The jobs could not be reread: \(error.localizedDescription)")])
        }
        fields["read_with"] = .object(["action": .string("agent.read"), "args": .object(["agent": .string(job.agent), "job": .string(job.id)])])
        if !job.state.isTerminal {
            fields["stop_with"] = .object(["action": .string("agent.cancel"), "args": .object(["agent": .string(job.agent), "job": .string(job.id)])])
        }
        return fields
    }

    /// Hits over tries, from finished jobs: a try is a check that judged; one that could not run is no try.
    static func record(contact: String, kind: String, in jobs: [AgentJob]) -> (hits: Int, tries: Int) {
        let judged = jobs.filter { $0.contact == contact && $0.kind == kind && $0.state.isTerminal }
            .compactMap(\.check?.verdict).filter { $0 != .unavailable }
        return (judged.filter { $0 == .passed }.count, judged.count)
    }


    static func refused(_ reason: String, _ detail: String, path: String) -> JSONValue {
        .object(["status": .string("refused"), "reason": .string(reason), "effects": .string("none"), "sent": .bool(false),
                 "argument_path": .string(path), "detail": .string(detail)])
    }

    static func failed(_ detail: String, effects: String, job: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["status": .string("failed"), "effects": .string(effects), "detail": .string(detail)]
        if let job { fields["job"] = .string(job) }
        return .object(fields)
    }
}
