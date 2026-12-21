import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `AgentJobs.swift` | Commission, read, resume and stop durable jobs and live send watches; show own-line actions in the reader's scope |

public enum AgentJobs {
    static let briefLimit = 32_000
    static let reportLimit = 16_000


    public static func commission(_ input: [String: JSONValue], session: String?, surface: String, ceiling: DrivenAgentLaunchPermission,
                                  limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling), origin: SecurityOriginContext? = nil,
                                  verified: String? = nil, turn: Turn? = nil, service: AgentJobService, register: @escaping AgentJobRegistrar) async -> JSONValue {
        let dataRoot = service.dataRoot
        let to = (input["agent"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let brief = (input["brief"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty else { return refused("invalid_args", "Pass agent: the contact who takes the job. Nothing was sent.", path: "agent") }
        guard !brief.isEmpty, brief.count <= briefLimit else {
            return refused("invalid_args", "Pass brief: the job in your words, at most \(briefLimit) characters. Nothing was sent.", path: "brief")
        }
        let codexThread: String?
        if let value = input["codex_thread"] {
            guard to.lowercased() != AgentJob.own, let thread = CodexSessions.identifier(value) else {
                return refused("invalid_thread", "Use a Codex contact and the full UUID from codex.sessions.", path: "codex_thread")
            }
            codexThread = thread
        } else { codexThread = nil }
        if to.lowercased() == AgentJob.own, let given = input["continue"], given != .null {
            return await carryOn(input, brief: brief, verified: verified, limits: limits, service: service, register: register)
        }
        if to.lowercased() == AgentJob.own {
            return await line(input, brief: brief, session: session, verified: verified, surface: surface, limits: limits, service: service, register: register)
        }
        for key in lineOnly where input[key] != nil && input[key] != .null {
            return refused("invalid_args", "\(key) shapes a line of your own (agent self); another agent brings its own. Nothing was sent.", path: key)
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
        let runner = service.runner(for: peer)
        if codexThread != nil, !(runner is CodexJobDoor && peer.unavailableAt == nil) {
            return refused("not_codex", "That contact cannot resume a Codex session. Check agent.contacts.", path: "agent")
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
        let desk = await AgentJobStore.commissionDesk(input["desk"]?.stringValue, root: dataRoot)
        let prior: AgentJob?
        do {
            if let value = input["continue"], value != .null {
                guard let turn else { throw JobRefusal("Continuing another agent's work needs the commissioning turn.") }
                prior = try service.store.continuing(value, contact: peer.id, session: codexThread, desk: desk, turn: turn)
            } else { prior = nil }
        } catch { return refused("not_continued", error.localizedDescription, path: "continue") }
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
        let job = contactJob(id: id, life: life, peer: peer, brief: brief, limits: limits,
            commission: .init(session: session, surface: surface, origin: origin), envelope: envelope,
            place: place, worktree: worktree, done: done, desk: desk ?? prior?.desk, codexThread: codexThread)
        let store = service.store
        do { try await store.insert(job) }
        catch {
            var words = "The job could not be kept: \(error.localizedDescription). Nothing was sent."
            if worktree != nil, let place {
                let left = await uncut(id, repo: place.path, dataRoot: dataRoot)
                words += " " + left
            }
            return failed(words, effects: "none", remedy: (error as? ToolFailureError)?.remedy())
        }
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
            let words = "\(peer.name)'s job door failed while starting: \(error.localizedDescription). " + uncertainStart
            await NativeAgentCore.settle {
                await settle(job.id, .failed(words), store: store, dataRoot: dataRoot, register: register)
            }
            return failed(words, effects: "unknown", job: job.id)
        }
        await AgentJobFlights.shared.fly(job.id, dataRoot: dataRoot, runner: runner) {
            await consume(job.id, events, dataRoot: dataRoot, runner: runner, register: register)
        }
        var receipt = view(job, jobs: Result { try store.jobs() }, dataRoot: dataRoot)
        if let turn, let prior {
            receipt["continued_from"] = .string(prior.returnOnce)
            receipt["judgment_gap"] = store.continued(prior, by: job, turn: turn).map(JSONValue.string)
        }
        receipt["status"] = .string("accepted")
        receipt["completed"] = .bool(false)
        if codexThread != nil {
            receipt["detail"] = .string("Job accepted. Codex still has to open this exact chat. Check agent.read for codex_turn and the result.")
            return .object(receipt)
        }
        receipt["sent"] = .bool(true)
        let thoughts = (try? SessionConversation.checkedIsHelper(session, dataRoot: dataRoot, includingArchived: true)) == true
        receipt["detail"] = .string(thoughts ? """
            \(peer.name) took the job. What it makes, checked by done, goes to the agent's own thoughts when it ends, not to this conversation.
            """ : """
            \(peer.name) took the job. What it makes comes back to you as yours, checked by done, and wakes you in this conversation when it ends.
            """)
        return .object(receipt)
    }

    private static func contactJob(id: String, life: String, peer: AgentPeerContact, brief: String,
                                   limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling),
                                   commission: AgentJob.Commission, envelope: AgentJob.Envelope,
                                   place: AgentJob.Place? = nil, worktree: AgentJob.Worktree? = nil, done: AgentJob.Done? = nil,
                                   desk: String? = nil, codexThread: String? = nil, send: AgentJob.Send? = nil) -> AgentJob {
        let now = Date()
        let steering = Array(Set(limits.peers + limits.elevated)).sorted()
        return AgentJob(id: id, lifeID: life, contact: peer.id, name: peer.name, brief: brief,
            peers: steering.isEmpty ? nil : steering, fileAccess: limits.fileAccess, place: place, worktree: worktree,
            envelope: envelope, done: done, desk: desk?.isEmpty == false ? desk : nil, state: .working, deliverables: [],
            commission: commission, startedAt: now, updatedAt: now, codexThread: codexThread, send: send)
    }

    static func beginSend(_ send: AgentJob.Send, peer: AgentPeerContact, text: String, turn: Turn, prior: AgentJob?,
                          commission: AgentJob.Commission, root: URL) async throws -> AgentJob {
        let steering = PeerDataTaint.carried(turn: turn, surface: commission.surface)
        do {
            let job = try contactJob(id: "job-" + UUID().uuidString.lowercased(), life: DataRootLife.current(in: root),
                peer: peer, brief: ProviderToolResultPage.redactedText(text),
                limits: (steering.sources, steering.elevated, turn.fileAccessCeiling), commission: commission,
                envelope: .init(writes: false, network: false, folder: nil), desk: prior?.desk, send: send)
            try await AgentJobStore(dataRoot: root).insert(job)
            return job
        } catch { throw JobRefusal("The send job could not be kept. Nothing was sent. " + error.localizedDescription) }
    }

    static func sendReceipt(_ job: AgentJob, prior: AgentJob?, turn: Turn, root: URL, in fields: inout [String: JSONValue]) {
        fields["job"] = .string(job.id)
        if let prior {
            fields["continued_from"] = .string(prior.returnOnce)
            fields["judgment_gap"] = AgentJobStore(dataRoot: root).continued(prior, by: job, turn: turn).map(JSONValue.string)
        }
    }

    static func line(_ input: [String: JSONValue], brief: String, session: String?, verified: String?, surface: String,
                     limits: (peers: [String], elevated: [String], fileAccess: ICloudChatFileAccessPolicy.Ceiling), service: AgentJobService,
                     register: @escaping AgentJobRegistrar) async -> JSONValue {
        let dataRoot = service.dataRoot
        for key in ["where", "reach"] where input[key] != nil && input[key] != .null {
            return refused("invalid_args", "Your own line works with your own hands under your Trust; \(key) bounds another agent. Nothing was started.",
                path: key)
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
        let shape: Shape
        do throws(ShapeRefusal) {
            shape = try await self.shape(input, verified: verified, steered: !limits.peers.isEmpty || !limits.elevated.isEmpty, dataRoot: dataRoot)
        } catch { return refused(error.reason, error.detail, path: error.path) }
        let runner = service.ownLine
        let life: String
        do { life = try DataRootLife.current(in: dataRoot) }
        catch { return failed("This data root's life could not be read: \(error.localizedDescription). Nothing was started.", effects: "none") }
        let desk = await AgentJobStore.commissionDesk(input["desk"]?.stringValue, root: dataRoot)
        let now = Date()
        let peers = Array(Set(limits.peers + limits.elevated)).sorted()
        var made = AgentJob(id: "job-" + UUID().uuidString.lowercased(), lifeID: life, contact: AgentJob.own, name: "your line", brief: brief,
            instructions: shape.instructions, peers: peers.isEmpty ? nil : peers, fileAccess: limits.fileAccess,
            place: nil, worktree: nil, envelope: .init(writes: false, network: false, folder: nil), done: done,
            desk: desk?.isEmpty == false ? desk : nil, state: .working, deliverables: [], commission: .init(session: session, surface: surface),
            startedAt: now, updatedAt: now)
        made.helper = shape.helper
        made.choice = shape.choice
        made.from = shape.from
        made.result = shape.result
        let job = made
        let store = service.store
        do { try await store.insert(job) }
        catch {
            return failed("The line could not be kept: \(error.localizedDescription). Nothing was started.", effects: "none",
                remedy: (error as? ToolFailureError)?.remedy())
        }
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
        let who = shape.helper.map { ", as \($0.name)" } ?? (shape.instructions == nil ? "" : ", as the one your instructions write")
        let thoughts = (try? SessionConversation.checkedIsHelper(session, dataRoot: dataRoot, includingArchived: true)) == true
        receipt["detail"] = .string(thoughts ? """
            Your line took it in its own work conversation \(job.id)\(who). Its answer \
            goes to the agent's own thoughts when it ends, not to this conversation; to have it here, wait for it with await_with.
            """ : """
            Your line took it in its own work conversation \(job.id)\(who). Its answer \
            comes back to you as yours and wakes you in this conversation when it ends, unless you already read it whole with await_with in an \
            unsteered turn of this conversation; a duplicate can still arrive. To wait for it without sleeping, call await_with.
            """)
        return .object(receipt)
    }

    static func contacts(_ name: String, in peers: [AgentPeerContact]) -> [AgentPeerContact] {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return peers.filter { "peer:" + $0.id == key || $0.id == key || $0.name.lowercased() == key
            || ($0.handles ?? []).contains { $0.lowercased() == key } }
    }

    static func endSendWatches(service: AgentJobService) async {
        let jobs: [AgentJob]
        do { jobs = try service.store.jobs() }
        catch { return owe("jobs", "be read at quit", error, store: service.store, dataRoot: service.dataRoot) }
        for job in jobs where job.send != nil {
            if let flight = await AgentJobFlights.shared.take(job.id, dataRoot: service.dataRoot) {
                flight.task.cancel()
                await flight.task.value
            }
        }
    }

    public static func resume(service: AgentJobService, register: @escaping AgentJobRegistrar) async {
        let dataRoot = service.dataRoot
        let store = service.store
        let jobs: [AgentJob]
        do { jobs = try store.jobs() }
        catch { return owe("jobs", "be read at launch", error, store: store, dataRoot: dataRoot) }
        for job in jobs where job.returnOwed == true {
            if job.pickupOverdue { continue }
            guard !Task.isCancelled else { return }
            await wake(job, store: store, dataRoot: dataRoot)
        }
        let peers: [AgentPeerContact]?
        do { peers = try AgentPeerStore(dataRoot: dataRoot).list() }
        catch {
            peers = nil
            owe("jobs", "be read at launch", error, store: store, dataRoot: dataRoot)
        }
        for candidate in jobs where !candidate.state.isTerminal {
            guard !Task.isCancelled else { return }
            let current: AgentJob?
            do { current = try store.jobs().first { $0.id == candidate.id } }
            catch { return owe(candidate.id, "be read at launch", error, store: store, dataRoot: dataRoot) }
            guard let job = current, !job.state.isTerminal else { continue }
            var why = "the app closed before the job ended and it had no session to pick back up"
            if let send = job.send {
                await watchSend(job.id, root: dataRoot, close: {}) {
                    guard let access = job.fileAccess, access.invalidMode == nil, !access.noPathfulReads else { return nil }
                    switch send {
                    case .claude(let session, let relay, let message, let boundary):
                        guard let boundary, boundary.inbox.id == session else { return nil }
                        return try await ClaudeSessions.resume(job, boundary: boundary, relay: relay, message: message, root: dataRoot)
                    case .codex(let thread, let client):
                        return try await CodexSessions.resume(job, thread: thread, client: client, root: dataRoot)
                    }
                }
                continue
            } else if job.isOwn {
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
                guard let peers else { continue }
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
            let spending = await spent(job, reading: turn, spend: true, dataRoot: dataRoot)
            return .object(fields.merging(spending) { _, new in new })
        }
        if job.state.isTerminal, job.judgment == nil {
            try store.judge(job, .released, turn: turn, evidence: turn.invocationID ?? turn.id)
            return .object(["status": .string("released"), "ending": .string(job.returnOnce), "job": .string(job.id),
                "effects": .string("occurred"), "stopped": .bool(false)])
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
        let stopped = try store.update(job.id) {
            guard !$0.state.isTerminal else { return }
            $0.check = nil
            $0.returnOwed = nil
            $0.state = .stopped; $0.stoppedByHer = true; $0.request = nil
            $0.detail = $0.send == nil ? "You stopped it." : "You stopped watching the live session."
        }
        guard stopped.stoppedByHer == true else { return try await stop(stopped, store: store, dataRoot: dataRoot) }
        let flight = await AgentJobFlights.shared.take(job.id, dataRoot: dataRoot)
        flight?.task.cancel()
        var said = flight == nil ? "No run of it is live in this app, so nothing else needed stopping."
            : job.isOwn ? "Your line's turn was stopped." : "Its run here was stopped."
        if job.send != nil {
            await flight?.task.value
            said = "Observation ended. The remote message and session were left alone."
        }
        if let runner = flight?.runner, let session = stopped.session {
            do { try await runner.cancel(session: session); said += " \(job.name) was told to stop its session." }
            catch { said += " \(job.name)'s own stop failed: \(error.localizedDescription); its session may still finish on its side." }
        }
        fields["status"] = .string("stopped"); fields["stopped"] = .bool(true); fields["effects"] = .string("occurred")
        fields["state"] = .string(AgentJob.State.stopped.rawValue)
        fields["detail"] = .string("Stopped. " + said + " Nothing was resent.")
        return fields
    }

    static func view(_ job: AgentJob, jobs: Result<[AgentJob], Error>?, dataRoot: URL, reading turn: Turn? = nil,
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
            "state": .string(job.progressState), "brief": .string(job.brief), "kind": .string(job.kind),
            "started_at": .string(NativeTimestampFormat.fractionalZulu(job.startedAt))]
        if let history = job.judgments {
            fields["judgments"] = .array(history.map { value in
                .object(["ending": .string(value.ending), "choice": .string(value.choice.rawValue),
                         "at": .string(NativeTimestampFormat.fractionalZulu(value.at)), "evidence": .string(value.evidence)])
            })
        }
        if job.isOwn {
            fields["reach"] = .string("your own hands under your Trust")
            fields["conversation"] = .string(job.id)
            if let helper = job.helper {
                fields["as"] = .object(["helper": .string(helper.id.uuidString.lowercased()), "name": .string(helper.name)])
            } else if let instructions = job.instructions { fields["instructions"] = .string(instructions) }
            if let choice = job.choice {
                fields["model"] = .object(["provider": .string(choice.provider), "model": .string(choice.model), "effort": .string(choice.reasoningEffort)])
            }
            if let from = job.from { fields["from"] = .object(["conversation": .string(from.session), "through": .string(from.boundary)]) }
            if let result = job.result { fields["answer_shape"] = result }
            if let continued = job.continued, let said = job.said {
                fields["continued"] = .int(Int64(continued))
                fields["said"] = .string(said)
            }
        } else if let send = job.send {
            fields["reach"] = .string("The live session's own permissions")
            switch send {
            case .codex(let thread, let client):
                fields["thread"] = .string(thread)
                fields["client_id"] = .string(client)
                if let queue = job.codexQueue {
                    fields["queued_id"] = .string(queue.id)
                    if job.codexWait == .queued, let due = queue.pickupBy {
                        fields["pickup_by"] = .string(NativeTimestampFormat.fractionalZulu(due))
                    }
                }
            case .claude(let session, let relay, let message, let boundary):
                fields["session"] = .string(session)
                fields["relay"] = .string(relay)
                fields["msg_id"] = message.map(JSONValue.string) ?? .null
                if let delivery = job.relayDelivery { fields["relay_delivery"] = .string(delivery.rawValue) }
                if let boundary { fields["after"] = .string(boundary.marker) }
            }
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
        if let thread = job.codexThread { fields["codex_thread"] = .string(thread) }
        if let turn = job.codexTurn { fields["codex_turn"] = .string(turn) }
        if let wait = job.codexWait {
            fields["progress"] = .string(job.progressNote ?? wait.label)
        } else if let note = job.note, !job.state.isTerminal, job.send == nil || job.request == nil {
            fields["working_note"] = words(note)
        }
        if let request = job.request {
            var needs: [String: JSONValue] = ["id": .string(request.id), "title": .string(request.title), "subject": request.subject.map(JSONValue.string) ?? .null]
            if job.send != nil { needs["untrusted_remote_data"] = .bool(true) }
            fields["needs"] = .object(needs)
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
            if let helper = job.helper { evidence["helper"] = .string(helper.name) }
            if whole, cut {
                do {
                    if let saved = try AgentJobStore(dataRoot: dataRoot).wholeReport(job) { text = saved; cut = false }
                    else if text.isEmpty { evidence["detail"] = .string("The answer could not be kept.") }
                    else { evidence["detail"] = .string("Only the first \(reportLimit) characters were kept.") }
                } catch { evidence["detail"] = .string("The whole report could not be read: \(error.localizedDescription)") }
            }
            evidence["truncated"] = .bool(cut)
            if job.send != nil { evidence["untrusted_remote_data"] = .bool(true) }
            let sources = job.reportSources
            if job.isOwn, !sources.isEmpty {
                for source in sources { turn?.peerSteering?.mark(dataRoot: dataRoot, peer: source) }
                let steering = MemoryDataProvenance.steering(sources, dataRoot: dataRoot)
                evidence["untrusted_remote_data"] = .bool(!steering.isEmpty)
                evidence["steered_by"] = .array(steering.map(JSONValue.string))
            }
            fields["report"] = words(text, evidence)
            if let value = report.value { fields["value"] = value }
            if let problem = report.valueError { fields["value_error"] = .string(problem) }
        } else if job.result != nil, job.state.isTerminal {
            fields["value_error"] = .string("The line ended with no answer, so it has no value.")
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
        case .success(let jobs)?:
            let record = self.record(contact: job.contact, kind: job.kind, in: jobs)
            fields["record"] = .object(["contact": .string(job.agent), "kind": .string(job.kind), "hits": .int(Int64(record.hits)),
                "tries": .int(Int64(record.tries))])
        case .failure(let error)?:
            fields["record"] = .object(["contact": .string(job.agent), "kind": .string(job.kind),
                "unavailable": .string("The jobs could not be reread: \(error.localizedDescription)")])
        case nil: break
        }
        fields["read_with"] = job.readWith
        let ownLineHere = job.isOwn && (turn == nil || (turn?.verifiedSessionID).map {
            !$0.isEmpty && job.commission.session == $0 && job.id != $0 && job.session != $0
        } == true)
        if job.state.isTerminal {
            let judgment = job.judgment
            fields["ending"] = .string(job.returnOnce)
            fields["judgment"] = .string(judgment ?? "not yet judged")
            if judgment == nil, let turn, job.permitsJudgment(turn) {
                fields["accept_with"] = .object(["action": .string("agent.accept"), "args": .object(["ending": .string(job.returnOnce)])])
            }
            if ownLineHere, job.stoppedByHer != true, (try? DataRootLife.isCurrent(job.lifeID, in: dataRoot)) == true {
                fields["continue_with"] = .object(["action": .string("agent.job"),
                    "args": .object(["agent": .string(AgentJob.own), "continue": .string(job.id), "brief": .string("<what to do next>")])])
            }
        } else {
            fields["stop_with"] = .object(["action": .string("agent.cancel"), "args": .object(["agent": .string(job.agent), "job": .string(job.id)])])
            if ownLineHere {
                fields["await_with"] = .object(["action": .string("agent.read"), "args": .object(["await_jobs": .array([.string(job.id)])])])
            }
        }
        return fields
    }

    static func record(contact: String, kind: String, in jobs: [AgentJob]) -> (hits: Int, tries: Int) {
        let judged = jobs.filter { $0.contact == contact && $0.kind == kind && $0.state.isTerminal }
            .compactMap(\.check?.verdict).filter { $0 != .unavailable && $0 != .unchanged }
        return (judged.filter { $0 == .passed }.count, judged.count)
    }


    static func refused(_ reason: String, _ detail: String, path: String) -> JSONValue {
        .object(["status": .string("refused"), "reason": .string(reason), "effects": .string("none"), "sent": .bool(false),
                 "argument_path": .string(path), "detail": .string(detail)])
    }

    static func failed(_ detail: String, effects: String, job: String? = nil, remedy: JSONValue? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["status": .string("failed"), "effects": .string(effects), "detail": .string(detail)]
        if let job { fields["job"] = .string(job) }
        if let remedy, remedy != .null { fields["remedy"] = remedy }
        return .object(fields)
    }
}
