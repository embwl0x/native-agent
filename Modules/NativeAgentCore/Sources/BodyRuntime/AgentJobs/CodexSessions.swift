import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
import SenseCore
import MindCore
// Blueprint: | `CodexSessions.swift` | Codex account limits, approved connections, thread reads, queue submissions and exact stops. |

enum CodexSessions {
    typealias Fields = [String: JSONValue]

    static func perform(_ action: String, input: Fields, permission: DrivenAgentLaunchPermission, turn: Turn,
                        commission: AgentJob.Commission, root: URL) async -> JSONValue {
        let writing = action == "codex.queue" || action == "codex.stop"
        let queuing = action == "codex.queue"
        let interrupt = action == "codex.stop" && input["turn"] != nil
        let client = queuing ? UUID().uuidString.lowercased() : SessionStory.identifier(input["client_id"])
        var resolved = SessionStory.identifier(input["thread"])
        let prefix = queuing || action == "codex.read" ? SessionStory.shortID(input["thread"]) : nil
        let contact = JobDoors.SessionContact.codex
        if let refusal = contact.scopeRefusal(permission: permission, turn: turn) { return refusal }
        if action != "codex.sessions", resolved == nil, prefix == nil {
            return AgentJobs.refused("invalid_thread", "Use the full thread UUID from codex.sessions.", path: "thread")
        }
        if input["client_id"] != nil && client == nil || action == "codex.stop" && (interrupt == (client != nil)) {
            return AgentJobs.refused("invalid_target", "Use the exact queued client_id or one live turn ID.", path: "client_id")
        }
        if interrupt, SessionStory.identifier(input["turn"]) == nil {
            return AgentJobs.refused("invalid_turn", "Use the exact turn UUID.", path: "turn")
        }
        if action == "codex.queue", (input["text"]?.nonblankString == nil || (input["text"]?.stringValue?.count ?? 0) > AgentJobs.briefLimit) {
            return AgentJobs.refused("invalid_message", "Pass 1–32000 characters of text.", path: "text")
        }
        let peer: AgentPeerContact
        let approved: AgentACPExecutable
        let environment: [String: String]
        do {
            peer = try contact.select(input["agent"]?.stringValue, root: root)
            if let ask = turn[SessionStory.Ask.self], ask.agent != "peer:" + peer.id || ask.session != resolved {
                throw JobRefusal("The earlier read belongs to a different Codex contact or thread.")
            }
            if writing {
                try contact.requireWrite(permission: permission, turn: turn, contact: peer)
                if let resolved { try JobDoors.requireNoActiveSessionJob(resolved, root: root) }
            }
            let row = try JobDoors.recipe(peer).row
            approved = try JobDoors.approved(peer, row: row, dataRoot: root)
            environment = try row.installation.launchEnvironment()
        } catch {
            return AgentJobs.refused("codex_unavailable", error.localizedDescription, path: "agent")
        }
        let pickupBy: Date?
        if let value = input["pickup_by"] {
            guard queuing, let owner = turn.verifiedSessionID, !owner.isEmpty, owner == commission.session,
                  let date = NativeTimestampFormat.parseOptionalISO8601FractionalFirst(value.nonblankString), date > Date() else {
                return AgentJobs.refused("invalid_pickup", "Use a future ISO 8601 pickup_by in the commissioning conversation.", path: "pickup_by")
            }
            pickupBy = date
        } else { pickupBy = nil }
        let source = Source(peer: peer.id, endpoint: peer.endpoint, root: root, approved: approved, environment: environment)
        let agent = "peer:" + peer.id
        var result: Fields
        do {
            let budget = OperationWaitBudget().capped(seconds: 25)
            if queuing, let prefix {
                let saved = try await OperationWaitBudget.withDeadline(seconds: 25, budget: budget) { _ in
                    try await consult(source, turn: turn) { rpc in
                        try await thread(startingWith: prefix, archived: false, rpc: rpc)
                    }
                }
                guard let id = SessionStory.identifier(saved["id"]) else { throw JobRefusal("I couldn't identify the Codex thread.") }
                try JobDoors.requireNoActiveSessionJob(id, root: root)
                resolved = id
            }
            let target = resolved
            result = try await OperationWaitBudget.withDeadline(seconds: 25, budget: budget) { _ in
                if queuing, let target, let client, let text = input["text"]?.stringValue {
                    let terms = try await AgentJobs.SendTerms(input, root: root)
                    let prior = try AgentJobStore(dataRoot: root).continuing(input["continue"], attempt: input["attempt"], contact: peer.id, session: target, desk: terms.desk, turn: turn)
                    return try await send(text, threadID: target, client: client, peer: peer, turn: turn, prior: prior,
                                          terms: terms, commission: commission, source: source, pickupBy: pickupBy)
                }
                if !writing {
                    return try await consult(source, turn: turn) { rpc in
                        try await lookup(action, input: input, agent: agent, target: target, prefix: prefix,
                                         client: client, turn: turn, source: source, rpc: rpc)
                    }
                }
                guard action == "codex.stop", let target else { throw JobRefusal("Unknown Codex action.") }
                let connection = try await Connection(approved: approved, environment: environment, proxy: interrupt)
                do {
                    let rpc = connection.rpc
                    let saved = try await thread(target, archived: input["archived"] == .bool(true), rpc: rpc)
                    let response: Fields
                    if let client {
                        response = try await withdraw(client, thread: target, rpc: rpc, source: source)
                    } else {
                        guard saved["status"]?.objectValue?["type"] == .string("active"),
                              let turnID = SessionStory.identifier(input["turn"]) else {
                            throw JobRefusal("The local Codex server does not own that exact active turn. Nothing was stopped.")
                        }
                        response = try await stop(turnID, thread: target, rpc: rpc, root: root, by: AgentJobs.tapped(turn))
                    }
                    return await connection.closed(response)
                } catch {
                    _ = await connection.close()
                    throw error
                }
            }
        } catch let refusal as JobRefusal {
            result = ["status": .string("refused"), "effects": .string("none"), "reason": .string("codex_refused"),
                      "detail": .string(refusal.message)]
        } catch {
            let issue = interrupt ? "Could not confirm a stop with the owning Codex server. " : ""
            result = ["status": .string("failed"), "effects": .string(writing && resolved != nil ? "unknown" : "none"),
                      "reason": .string("codex_unconfirmed"), "detail": .string(issue + error.localizedDescription)]
        }
        let target = resolved ?? SessionStory.identifier(result["thread"])
        if result["status"] == .string("withdrawn"), let target, let client {
            await stopSends(thread: target, clients: [client], root: root, by: AgentJobs.tapped(turn))
        }
        if let target { result["thread"] = .string(target) }
        if let client, let target {
            result["client_id"] = .string(client)
            var args: Fields = ["agent": .string(agent), "thread": .string(target), "client_id": .string(client)]
            if input["archived"] == .bool(true) { args["archived"] = .bool(true) }
            result["read_with"] = .object(["action": .string("codex.read"), "args": .object(args)])
        }
        contact.attribute(&result, to: peer, root: root, turn: turn)
        return .object(result)
    }

    private static func lookup(_ action: String, input: Fields, agent: String, target: String?, prefix: String?,
                               client: String?, turn: Turn, source: Source, rpc: JobRPC) async throws -> Fields {
        let root = source.root
        let jobs = try AgentJobStore(dataRoot: root).jobs()
        let local = await Presences.at(root).codex()
        let mine = Set(jobs.compactMap { $0.attempt?.id.lowercased() })
        let waking = turn.doorPreview == nil ? source : nil
        @Sendable func asking(_ target: String, beside: Int) -> Asking {
            let related = jobs.filter { job in
                guard !job.state.isTerminal, job.agent == agent else { return false }
                guard case .codex(let thread)? = job.send else { return job.send == nil }
                return thread == target && (client == nil || client == job.attempt?.id)
                    && turn.verifiedSessionID?.isEmpty == false && turn.verifiedSessionID == job.commission.session
            }
            let assigned = jobs.filter { job in
                job.destination != nil && job.agent == agent && (job.send?.session ?? job.codexThread) == target
                    && turn.verifiedSessionID != nil && job.commission.session == turn.verifiedSessionID
            }
            let reading = SessionStory.Reading(turn, action: action, input: input, session: target, agent: agent)
            return Asking(agent: agent, jobs: related, mine: mine, assigned: assigned, source: waking, room: SessionStory.room(turn, beside: beside),
                          reading: reading)
        }
        if action == "codex.sessions" {
            let all = Asking(agent: agent, jobs: jobs, mine: mine, source: waking, room: .open)
            return try await SessionStory.told(list(input, rpc: rpc, asking: all, local: local) { saved, thread, beside in
                try await read(thread, saved: saved, input: ["archived": input["archived"] ?? .bool(false)], client: nil, rpc: rpc,
                               asking: asking(thread, beside: beside), local: local)
            }, "ok", effects: "none")
        }
        let archived = input["archived"] == .bool(true)
        let saved: Fields
        if let target { saved = try await thread(target, archived: archived, rpc: rpc) }
        else if let prefix { saved = try await thread(startingWith: prefix, archived: archived, rpc: rpc) }
        else { throw JobRefusal("Choose a thread from codex.sessions.") }
        guard let id = SessionStory.identifier(saved["id"]) else { throw JobDoorFailure("A Codex session has no readable ID.") }
        return try await SessionStory.told(read(id, saved: saved, input: input, client: client, rpc: rpc, asking: asking(id, beside: 0),
                                   local: local), "ok", effects: "none")
    }

    private static func consult(_ source: Source, turn: Turn, _ lookup: @Sendable (JobRPC) async throws -> Fields) async throws -> Fields {
        if let reader = turn[Reader.self], reader.turnID == turn.id { return try await reader.observe(source, lookup) }
        let connection = try await Connection(approved: source.approved, environment: source.environment, proxy: false)
        do { return try await connection.closed(lookup(connection.rpc)) }
        catch {
            _ = await connection.close()
            throw error
        }
    }

    struct Source: Equatable, Sendable {
        let peer: String
        let endpoint: URL
        let root: URL
        let approved: AgentACPExecutable
        let environment: [String: String]
    }

    actor Reader: TurnPart {
        static let unset: Reader? = nil
        let turnID: String

        private var held: (source: Source, connection: Connection)?
        private var active: ScopedWaiter?
        private var settled = false

        init(_ turnID: String) { self.turnID = turnID }

        private func requireOpen() throws {
            guard !settled, !Task.isCancelled else { throw CancellationError() }
        }

        func observe(_ source: Source, _ lookup: @Sendable (JobRPC) async throws -> Fields) async throws -> Fields {
            try requireOpen()
            while let active {
                await active.park()
                try requireOpen()
            }
            let done = ScopedWaiter()
            active = done
            defer {
                active = nil
                done.resume()
            }
            let approved = source.approved, environment = source.environment
            let connection: Connection
            if let held, held.source == source {
                guard approved.isCurrent else {
                    await release()
                    throw AgentACPClient.Failure.executableChanged
                }
                connection = held.connection
            } else {
                await release()
                try requireOpen()
                connection = try await Connection(approved: approved, environment: environment, proxy: false)
                held = (source, connection)
            }
            do {
                try requireOpen()
                return try await lookup(connection.rpc)
            } catch {
                if await connection.rpc.connectionLost(after: error) || error is CancellationError {
                    await release()
                }
                throw error
            }
        }

        func close() async {
            settled = true
            await active?.park()
            await release()
        }

        private func release() async {
            guard let connection = held?.connection else { return }
            held = nil
            if let cleanup = await connection.close() {
                ModuleLog.app("[codex] Read connection cleanup for %@: %@", turnID, cleanup)
            }
        }
    }

    static func rateLimits(home: URL) async throws -> JSONValue {
        let process = ProcessInfo.processInfo.environment
        let executable = try CodexExecutable.resolveCodexExecutable(environment: process)
        let approved = try AgentACPExecutable.capture(path: executable.path)
        var environment = ManagedProcess.agentEnvironment(process)
        environment["CODEX_HOME"] = home.path
        environment["PATH"] = CodexExecutable.augmentedPath(environment["PATH"])
        let connection = try await Connection(approved: approved, environment: environment, proxy: false)
        let result: Result<JSONValue, Error>
        do { result = .success(try await connection.rpc.request("account/rateLimits/read", [:])) }
        catch { result = .failure(error) }
        if let issue = await connection.close() { throw JobDoorFailure(issue) }
        return try result.get()
    }

    struct Connection: Sendable {
        let process: AgentLineProcess
        let rpc: JobRPC
        let pump: Task<Void, Never>

        init(approved: AgentACPExecutable, environment: [String: String], proxy: Bool,
             filter: @escaping @Sendable (Fields) -> Bool = { _ in false }) async throws {
            let process = try await AgentLineProcess(executable: approved.path,
                arguments: proxy ? ["app-server", "proxy"] : ["app-server"],
                directory: FileManager.default.temporaryDirectory, environment: environment, approved: approved)
            let rpc = JobRPC(process, notificationFilter: filter)
            let pump = Task { await rpc.pump() }
            self.process = process
            self.rpc = rpc
            self.pump = pump
            do {
                try await rpc.initialize()
            } catch {
                _ = await close()
                throw error
            }
        }

        func close() async -> String? {
            let cleanup = await settle { await process.stop() }
            pump.cancel()
            await pump.value
            return cleanup
        }

        func closed(_ response: Fields) async -> Fields {
            var result = response
            if let cleanup = await close() { result["cleanup_issue"] = .string(cleanup) }
            return result
        }
    }

    private static func liveConnection(_ threadID: String, approved: AgentACPExecutable,
                                       environment: [String: String]) async throws -> Connection? {
        let connection: Connection
        do {
            connection = try await Connection(approved: approved, environment: environment, proxy: true) {
                receivesReturnEvent($0, thread: threadID)
            }
        } catch {
            try Task.checkCancellation()
            return nil
        }
        do {
            let loaded = try await connection.rpc.request("thread/loaded/list", [:])
            if loaded.objectValue?["data"]?.arrayValue?.contains(.string(threadID)) == true { return connection }
        } catch {
            _ = await connection.close()
            try Task.checkCancellation()
            return nil
        }
        _ = await connection.close()
        return nil
    }

    static func reading(_ job: AgentJob, thread id: String, client: String, watching: Bool, root: URL, recordOnly: Bool = false) async throws -> AgentJobs.SendEnding {
        guard SessionStory.identifier(.string(id)) == id, SessionStory.identifier(.string(client)) == client,
              try DataRootLife.isCurrent(job.lifeID, in: root) else { throw LostSight(why: .unreadable) }
        let peer = try JobDoors.SessionContact.codex.select(job.agent, root: root)
        guard peer.id == job.contact else { throw LostSight(why: .unreadable) }
        let row = try JobDoors.recipe(peer).row
        let approved = try JobDoors.approved(peer, row: row, dataRoot: root)
        let environment = try row.installation.launchEnvironment()
        let live = watching && !recordOnly && job.send != nil ? try await liveConnection(id, approved: approved, environment: environment) : nil
        let connection: Connection
        if let live { connection = live }
        else { connection = try await Connection(approved: approved, environment: environment, proxy: false) }
        let source = Source(peer: peer.id, endpoint: peer.endpoint, root: root, approved: approved, environment: environment)
        var watch = TurnWatch(job: job.id, root: root, thread: id, client: client, after: job.attempt?.after, sent: job.attempt?.sent, fileOnly: live == nil, queue: job.codexQueue,
                              matched: job.attempt?.called, request: job.request)
        watch.watching = watching
        guard watching else {
            var ending: AgentJobs.SendEnding
            do { ending = try await watch.read(connection.rpc, recovering: true) ?? watch.lost(watch.matched == nil ? .unmatched : .unreadable) }
            catch { ending = watch.lost(to: error) }
            (ending.called, ending.calledAt) = (watch.matched, watch.arrived)
            _ = await connection.close()
            return ending
        }
        if job.returnOwed == true, job.codexWait == .queued { watch.queue?.review = nil }
        var file: ReturnFile?
        defer { file?.cancel() }
        let ending: AgentJobs.SendEnding?
        do {
            let saved: Fields
            do { saved = try await thread(id, archived: false, rpc: connection.rpc) }
            catch is JobRefusal { saved = try await thread(id, archived: true, rpc: connection.rpc) }
            if live == nil { file = ReturnFile(saved) }
            if watch.matched == nil, let queue = watch.queue, queue.fileOnly != (live == nil) {
                watch.queue?.fileOnly = live == nil
                try AgentJobStore(dataRoot: root).update(job.id) {
                    if !$0.state.isTerminal, $0.codexTurn == nil { $0.codexQueue?.fileOnly = live == nil }
                }
            }
            await watch.listen(source, rpc: connection.rpc, file: file)
            if let live {
                ending = await observeReturn(watch, rpc: live.rpc, status: saved["status"]?.objectValue, recovering: true)
            } else {
                if file != nil {
                    ending = try await watch.readRecord(connection.rpc)
                } else { ending = try await watch.read(connection.rpc, recovering: true) }
            }
        } catch {
            _ = await connection.close()
            return watch.lost(to: error)
        }
        _ = await connection.close()
        if let ending {
            if live != nil { return try await afterLive(ending, watch: watch) }
            return ending
        }
        return await file?.observe(watch, approved: approved, environment: environment) ?? watch.lost(.unreadable)
    }

    private static func afterLive(_ ending: AgentJobs.SendEnding, watch: TurnWatch) async throws -> AgentJobs.SendEnding {
        guard case .unknown = ending.outcome, !Task.isCancelled else { return ending }
        let job = try AgentJobStore(dataRoot: watch.root).job(watch.job)
        guard !job.state.isTerminal, job.attempt?.id == watch.client, job.attempt?.stop == nil else { return ending }
        return try await reading(job, thread: watch.thread, client: watch.client, watching: true, root: watch.root, recordOnly: true)
    }

    private static func send(_ text: String, threadID: String, client: String, peer: AgentPeerContact, turn: Turn, prior: AgentJob?,
                             terms: AgentJobs.SendTerms, commission: AgentJob.Commission, source: Source, pickupBy: Date?) async throws -> Fields {
        let root = source.root, approved = source.approved, environment = source.environment
        let live = try await liveConnection(threadID, approved: approved, environment: environment)
        let connection: Connection
        if let live { connection = live }
        else { connection = try await Connection(approved: approved, environment: environment, proxy: false) }
        do {
            let saved = try await thread(threadID, archived: false, rpc: connection.rpc)
            let before = try await latest(threadID, rpc: connection.rpc)?["id"]?.nonblankString
            try unmoved(before, since: prior?.codexTurn)
            let job = try await AgentJobs.beginSend(.codex(thread: threadID), id: client, peer: peer, text: text, turn: turn, prior: prior,
                                                    terms: terms, commission: commission, root: root, checkout: saved["cwd"]?.nonblankString)
            var submitted: AgentJob
            do { submitted = try AgentJobs.claimSend(job, after: before ?? "start", root: root) }
            catch {
                await AgentJobs.unstartedSend(job, root: root, refused: true)
                throw JobRefusal(error.localizedDescription + " Nothing was sent.")
            }
            let file = live == nil ? ReturnFile(saved) : nil
            let queued: AgentJob.CodexQueue
            do {
                let id = try await queue(text, thread: threadID, client: client, rpc: connection.rpc)
                queued = .init(id: id, fileOnly: live == nil, pickupBy: pickupBy)
            } catch {
                file?.cancel()
                await AgentJobs.unstartedSend(job, root: root, refused: false)
                let current = try AgentJobStore(dataRoot: root).job(job.id)
                var entry = AgentJobs.sent(current, prior: prior, accepted: current.messageStanding?.heard == true, turn: turn, root: root)
                entry.detail = current.messageWord + ". " + error.localizedDescription
                var receipt = try SessionStory.told(entry, "unconfirmed", effects: "unknown")
                receipt["reason"] = .string("codex_unconfirmed")
                return await connection.closed(receipt)
            }
            submitted.codexQueue = queued
            var entry = AgentJobs.sent(submitted, prior: prior, accepted: true, turn: turn, root: root)
            entry.queuedID = queued.id
            entry.pickupBy = pickupBy.map(NativeTimestampFormat.fractionalZulu)
            entry.detail = queued.advice + " The job returns automatically."
            if AgentJobs.keep(job.id, store: AgentJobStore(dataRoot: root), { $0.codexQueue = queued }) == nil {
                entry.recordGap = "Queue confirmed but its receipt could not be saved."
            }
            let watch = TurnWatch(job: job.id, root: root, thread: threadID, client: client, after: before, sent: submitted.attempt?.sent,
                                  fileOnly: queued.fileOnly, queue: queued)
            guard live != nil else {
                guard let file else {
                    entry.returnWatch = "unavailable"
                    entry.detail = "Queued. I can’t watch this thread. A turn with this client ID would confirm pickup."
                    await AgentJobs.endSend(job.id, root: root, .lost(.unreadable, said: nil, seen: nil,
                        "Codex queued the message, but there is no watchable session file. The outcome is unknown. Nothing was resent."))
                    return try await connection.closed(SessionStory.told(entry, "queued", effects: "occurred"))
                }
                await AgentJobs.watchSend(job, root: root, close: { file.cancel(); _ = await connection.close() }) {
                    await watch.listen(source, rpc: connection.rpc, file: file)
                    var cursor = watch
                    do { if let ending = try await cursor.readRecord(connection.rpc) { return ending } }
                    catch { return cursor.lost(to: error) }
                    _ = await connection.close()
                    return await file.observe(cursor, approved: approved, environment: environment)
                }
                return try SessionStory.told(entry, "queued", effects: "occurred")
            }
            await AgentJobs.watchSend(job, root: root, close: {
                if let cleanup = await connection.close() {
                    ModuleLog.app("[codex] Return watch cleanup for %@: %@", job.id, cleanup)
                }
            }) {
                await watch.listen(source, rpc: connection.rpc, file: nil)
                let liveEnding = await observeReturn(watch, rpc: connection.rpc)
                return try await afterLive(liveEnding, watch: watch)
            }
            return try SessionStory.told(entry, "queued", effects: "occurred")
        } catch {
            _ = await connection.close()
            throw error
        }
    }

    static func available(_ id: String, rpc: JobRPC) async throws -> (thread: Fields, latest: String?) {
        let saved = try await thread(id, archived: false, rpc: rpc)
        guard saved["status"]?.objectValue?["type"] != .string("active"),
              saved["canAcceptDirectInput"] != .bool(false), saved["ephemeral"] != .bool(true) else {
            throw JobRefusal("Codex is busy or cannot take input in this thread. No turn started.")
        }
        let queued = try await rpc.request("thread/queue/list", ["threadId": .string(id), "limit": .int(1)])
        guard queued.objectValue?["data"]?.arrayValue?.isEmpty == true else {
            throw JobRefusal("This thread has pending input. Let its client handle it before starting another job.")
        }
        let last = try await latest(id, rpc: rpc)
        if let last {
            guard case .ended = savedState(last) else {
                throw JobRefusal("Codex has no confirmed end for the latest turn. Let its client finish. No message sent.")
            }
        }
        return (saved, last?["id"]?.nonblankString)
    }

    static func unmoved(_ latest: String?, since expected: String?) throws {
        guard let expected, latest != expected else { return }
        throw JobRefusal("This Codex thread moved since that ending: its latest turn is \(latest ?? "none"), and the one you are continuing was \(expected). "
            + "Read the thread before continuing. Its ending is still yours to judge.")
    }

    private static func queue(_ text: String, thread: String, client: String, rpc: JobRPC) async throws -> String {
        let sent = try await rpc.request("thread/queue/add", ["threadId": .string(thread),
            "clientUserMessageId": .string(client), "input": .array([.object(["type": .string("text"), "text": .string(text)])])])
        guard let row = sent.objectValue?["queuedSubmission"]?.objectValue, row["clientUserMessageId"] == .string(client),
              let id = row["id"]?.nonblankString else { throw JobDoorFailure("I haven’t seen the matching Codex queue receipt. A turn with this client ID can still confirm pickup.") }
        return id
    }

    private static func withdraw(_ client: String, thread: String, rpc: JobRPC, source: Source) async throws -> Fields {
        let root = source.root, peer = source.peer
        let store = AgentJobStore(dataRoot: root)
        let jobs = try store.jobs().filter { $0.send?.session == thread && $0.attempt?.id == client && $0.contact == peer }
        guard jobs.count <= 1 else { throw JobRefusal("Several jobs have that client ID. Nothing was withdrawn.") }
        let job = jobs.first
        if let job, !job.canWithdraw {
            throw JobRefusal(job.messageWord + ". " + job.label + ". Nothing was withdrawn.")
        }
        guard let id = try await pending(client, thread: thread, rpc: rpc) else {
            let params: Fields = ["threadId": .string(thread), "limit": .int(10), "sortDirection": .string("desc"), "itemsView": .string("summary")]
            let page = try await rpc.request("thread/turns/list", params)
            guard let rows = page.objectValue?["data"]?.arrayValue else { throw JobRefusal("I couldn’t read the turns. Nothing was withdrawn.") }
            let found = try await observed(rows, client: client, watches: jobs, source: source)
            if let match = found.first {
                if let job {
                    try store.update(job.id) {
                        guard $0.canWithdraw, $0.attempt?.id == client else { return }
                        $0.sawCodexTurn(match.id, thread: thread, at: nil)
                    }
                }
                let state = match.answer != nil && !match.unconfirmed ? "Answered" : "Arrived"
                throw JobRefusal("\(state) in Codex turn \(match.id). Nothing was withdrawn.")
            }
            throw JobRefusal("I couldn’t see this client ID in the queue or the latest turns. Only a matching queue entry can be withdrawn. Nothing changed.")
        }
        if let job {
            let latest = try store.job(job.id)
            guard latest.attempt?.id == client, latest.canWithdraw,
                  latest.codexQueue == nil || latest.codexQueue?.id == id else {
                throw JobRefusal("The saved send no longer matches this queue entry. Nothing was withdrawn.")
            }
        }
        let deletion = try await rpc.request("thread/queue/delete", ["threadId": .string(thread), "queuedSubmissionId": .string(id)])
        guard deletion.objectValue?["deleted"] == .bool(true) else { throw JobDoorFailure("Codex didn’t confirm removal of that queue entry. I can’t tell whether it was withdrawn.") }
        var result = try SessionStory.told(CodexStopped(thread: thread, stopped: true, queuedID: id), "withdrawn", effects: "occurred")
        result["detail"] = .string("I found the exact pending message in Codex and withdrew it before it started.")
        return result
    }

    static func latest(_ thread: String, rpc: JobRPC, items: Bool = false) async throws -> Fields? {
        let params: Fields = ["threadId": .string(thread), "limit": .int(1), "sortDirection": .string("desc"), "itemsView": .string(items ? "summary" : "notLoaded")]
        let current = try await rpc.request("thread/turns/list", params)
        guard let rows = current.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turn list.") }
        guard let first = rows.first else { return nil }
        guard let row = historyTurn(first), row["status"]?.nonblankString != nil else { throw JobDoorFailure("Incomplete Codex turn.") }
        return row
    }

    private static func sends(_ thread: String, clients: Set<String>, turn: String?, store: AgentJobStore) throws -> [(job: AgentJob, client: String)] {
        guard !clients.isEmpty else { return [] }
        return try store.jobs().compactMap { job in
            guard !job.state.isTerminal || turn == nil && job.canWithdraw, case .codex(let target)? = job.send, target == thread, let client = job.attempt?.id, clients.contains(client),
                  turn == nil || job.codexTurn == nil || job.codexTurn == turn else { return nil }
            return (job, client)
        }
    }

    private static func clients(of turn: Fields?) -> Set<String> {
        Set((turn?["items"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["type"] == .string("userMessage") }
            .compactMap { SessionStory.identifier($0["clientId"]) })
    }

    private static func stopSends(thread: String, clients: Set<String>, root: URL, by asker: AgentJob.Attempt.Asker,
                                  interrupted: AgentJobs.SendEnding? = nil) async {
        let store = AgentJobStore(dataRoot: root)
        do {
            for (job, client) in try sends(thread, clients: clients, turn: interrupted?.called, store: store) {
                if let interrupted, let turn = interrupted.called {
                    try await AgentJobs.liveProgress(job.id, root: root, turn: turn, waiting: nil)
                    if job.attempt?.background?.outstanding == true { continue }
                    await AgentJobs.endSend(job.id, root: root, interrupted)
                } else {
                    try store.update(job.id) {
                        guard $0.attempt?.id == client, $0.canWithdraw else { return }
                        $0.attempt?.withdrawnAt = Date()
                    }
                    if job.state.isTerminal { continue }
                    _ = try store.requestStop(job.id, attempt: client, by: asker)
                    await AgentJobs.endSend(job.id, root: root, AgentJobs.SendEnding(.stopped((asker == .user ? "the user" : "you") + " withdrew it before Codex started it")),
                                            told: asker == .agent)
                }
                _ = await AgentJobFlights.shared.stop(job.id, dataRoot: root, how: .quit)
            }
        } catch { AgentJobs.unkept(thread, "stop the withdrawn send", error) }
    }

    private static func stop(_ turnID: String, thread: String, rpc: JobRPC, root: URL, by asker: AgentJob.Attempt.Asker) async throws -> Fields {
        guard let row = try await latest(thread, rpc: rpc, items: true),
              row["id"] == .string(turnID), savedState(row) == .running else {
            throw JobRefusal("The local server does not show that exact running turn. Nothing was stopped.")
        }
        let store = AgentJobStore(dataRoot: root)
        do {
            for (job, client) in try sends(thread, clients: clients(of: row), turn: turnID, store: store) {
                try store.update(job.id) { if !$0.state.isTerminal, $0.attempt?.id == client, $0.attempt?.stop == nil { $0.attempt?.stopBy = asker } }
            }
        } catch { AgentJobs.unkept(thread, "save who asked for the interruption", error) }
        _ = try await rpc.request("turn/interrupt", ["threadId": .string(thread), "turnId": .string(turnID)])
        let check = try await latest(thread, rpc: rpc, items: true)
        let ended = check.map { $0["id"] == .string(turnID) && savedState($0) == .ended(.interrupted) } ?? false
        if ended, let check {
            var evidence = TurnEvidence()
            evidence.observe(JSONValue.objectArray(row["items"]))
            evidence.observe(JSONValue.objectArray(check["items"]))
            if !evidence.children.outstanding {
                await stopSends(thread: thread, clients: clients(of: check), root: root, by: asker,
                                interrupted: evidence.ending(.interrupted, turn: turnID))
            }
        }
        return try SessionStory.told(CodexStopped(thread: thread, stopped: ended, turn: turnID), ended ? "completed" : "interrupt_requested", effects: "occurred")
    }
}
