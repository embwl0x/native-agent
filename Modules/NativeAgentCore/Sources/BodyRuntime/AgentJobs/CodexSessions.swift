import Foundation
import Synchronization
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
import SenseCore
import MindCore
// Blueprint: | `CodexSessions.swift` | Account limits and approved per-turn session reads, queue receipts and one return watch per send, with bounded file bursts and immediate live events. |

enum CodexSessions {
    typealias Fields = [String: JSONValue]

    static func identifier(_ value: JSONValue?) -> String? {
        guard let raw = value?.stringValue, let id = UUID(uuidString: raw),
              id.uuidString.lowercased() == raw.lowercased() else { return nil }
        return id.uuidString.lowercased()
    }

    static func told(_ answer: some DoorAnswer, _ status: String, effects: String) throws -> Fields {
        try answer.fields().merging(["status": .string(status), "effects": .string(effects)]) { $1 }
    }

    static func perform(_ action: String, input: Fields, permission: DrivenAgentLaunchPermission, turn: Turn,
                        commission: AgentJob.Commission, root: URL) async -> JSONValue {
        let writing = action == "codex.queue" || action == "codex.stop"
        let queuing = action == "codex.queue"
        let interrupt = action == "codex.stop" && input["turn"] != nil
        let client = queuing ? UUID().uuidString.lowercased() : identifier(input["client_id"])
        var resolved = identifier(input["thread"])
        let prefix = queuing || action == "codex.read" ? shortID(input["thread"]) : nil
        let contact = JobDoors.SessionContact.codex
        if let refusal = contact.scopeRefusal(permission: permission, turn: turn) { return refusal }
        if action != "codex.sessions", resolved == nil, prefix == nil {
            return AgentJobs.refused("invalid_thread", "Use the full thread UUID from codex.sessions.", path: "thread")
        }
        if input["client_id"] != nil && client == nil || action == "codex.stop" && (interrupt == (client != nil)) {
            return AgentJobs.refused("invalid_target", "Use the exact queued client_id or one live turn ID.", path: "client_id")
        }
        if interrupt, identifier(input["turn"]) == nil {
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
                guard let id = identifier(saved["id"]) else { throw JobRefusal("I couldn't identify the Codex thread.") }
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
                @Sendable func lookup(_ rpc: JobRPC) async throws -> Fields {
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
                        return Asking(agent: agent, jobs: related, mine: mine, assigned: assigned, source: waking, room: SessionStory.room(turn, beside: beside))
                    }
                    if action == "codex.sessions" {
                        let all = Asking(agent: agent, jobs: jobs, mine: mine, source: waking, room: .open)
                        return try await told(list(input, rpc: rpc, asking: all, local: local) { saved, thread, beside in
                            try await read(thread, saved: saved, input: ["archived": input["archived"] ?? .bool(false)], client: nil, rpc: rpc,
                                           asking: asking(thread, beside: beside), local: local)
                        }, "ok", effects: "none")
                    }
                    let archived = input["archived"] == .bool(true)
                    let saved: Fields
                    if let target { saved = try await thread(target, archived: archived, rpc: rpc) }
                    else if let prefix { saved = try await thread(startingWith: prefix, archived: archived, rpc: rpc) }
                    else { throw JobRefusal("Choose a thread from codex.sessions.") }
                    guard let id = identifier(saved["id"]) else { throw JobDoorFailure("A Codex session has no readable ID.") }
                    return try await told(read(id, saved: saved, input: input, client: client, rpc: rpc, asking: asking(id, beside: 0),
                                               local: local), "ok", effects: "none")
                }
                if !writing { return try await consult(source, turn: turn, lookup) }
                guard action == "codex.stop", let target else { throw JobRefusal("Unknown Codex action.") }
                let connection = try await Connection(approved: approved, environment: environment, proxy: interrupt)
                do {
                    let rpc = connection.rpc
                    let saved = try await thread(target, archived: input["archived"] == .bool(true), rpc: rpc)
                    let response: Fields
                    if let client {
                        response = try await withdraw(client, thread: target, rpc: rpc)
                    } else {
                        guard saved["status"]?.objectValue?["type"] == .string("active"),
                              let turnID = identifier(input["turn"]) else {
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
        let target = resolved ?? identifier(result["thread"])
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

    private struct Connection: Sendable {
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

    private final class FileSignals: Sendable {
        let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        private let state = Mutex((scheduled: false, summary: false, changes: 0))
        var changes: Int { state.withLock { $0.changes } }

        func changed() {
            let first = state.withLock { value in
                value.changes += 1
                guard !value.scheduled else { return false }
                value.scheduled = true
                return true
            }
            if first {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(120)) { [self] in
                    state.withLock { $0.scheduled = false }
                    events.continuation.yield()
                }
            }
        }

        func refresh() {
            state.withLock { $0.summary = true }
            events.continuation.yield()
        }

        func takeSummary() -> Bool {
            state.withLock { value in
                defer { value.summary = false }
                return value.summary
            }
        }
    }

    private struct ReturnFile: Sendable {
        let signals: FileSignals
        let cancel: @Sendable () -> Void

        init?(_ saved: Fields) {
            guard let path = saved["path"]?.nonblankString else { return nil }
            let signals = FileSignals()
            let watcher = FileChangeWatcher(paths: [URL(fileURLWithPath: path)], observing: nil, noFollow: true,
                onFailure: { _ in
                    signals.refresh()
                    signals.events.continuation.finish()
                }, observed: { _, _ in signals.changed() })
            guard watcher.isArmed else {
                watcher.cancel()
                return nil
            }
            self.signals = signals
            cancel = {
                signals.events.continuation.finish()
                watcher.cancel()
            }
        }

        func observe(_ watch: TurnWatch, approved: AgentACPExecutable, environment: [String: String]) async -> AgentJobs.SendEnding {
            var watch = watch
            do { return try await follow(&watch, approved: approved, environment: environment) ?? watch.lost(.gone) }
            catch { return watch.lost(to: error) }
        }

        private func follow(_ watch: inout TurnWatch, approved: AgentACPExecutable, environment: [String: String]) async throws -> AgentJobs.SendEnding? {
            defer {
                ModuleLog.app("[codex] File watch %@ ended after %ld changes, %ld head and %ld summary reads. Last match %@",
                              watch.job, signals.changes, watch.headReads, watch.summaryReads, watch.lastStatus + (watch.timed ? " timed" : " no end"))
            }
            var events = signals.events.stream.makeAsyncIterator()
            guard await events.next() != nil else { return nil }
            try Task.checkCancellation()
            let reader = try await Connection(approved: approved, environment: environment, proxy: false)
            do {
                repeat {
                    if let ending = try await watch.read(reader.rpc, forceSummary: signals.takeSummary()) {
                        _ = await reader.close()
                        return ending
                    }
                } while await events.next() != nil
                _ = await reader.close()
                return nil
            } catch {
                _ = await reader.close()
                throw error
            }
        }
    }

    static func again(_ job: AgentJob, thread: String, attempt: AgentJob.Attempt, root: URL) async throws -> Earlier {
        guard identifier(.string(thread)) == thread else { throw LostSight(why: .unmatched) }
        let peer = try JobDoors.SessionContact.codex.select(job.agent, root: root)
        let row = try JobDoors.recipe(peer).row
        let connection = try await Connection(approved: JobDoors.approved(peer, row: row, dataRoot: root),
                                              environment: row.installation.launchEnvironment(), proxy: false)
        do {
            let found = try await earlier(attempt, thread: thread, rpc: connection.rpc)
            _ = await connection.close()
            return found
        } catch {
            _ = await connection.close()
            throw error
        }
    }

    static func reading(_ job: AgentJob, thread id: String, client: String, watching: Bool, root: URL) async throws -> AgentJobs.SendEnding {
        guard identifier(.string(id)) == id, identifier(.string(client)) == client,
              try DataRootLife.isCurrent(job.lifeID, in: root) else { throw LostSight(why: .unreadable) }
        let peer = try JobDoors.SessionContact.codex.select(job.agent, root: root)
        guard peer.id == job.contact else { throw LostSight(why: .unreadable) }
        let row = try JobDoors.recipe(peer).row
        let approved = try JobDoors.approved(peer, row: row, dataRoot: root)
        let environment = try row.installation.launchEnvironment()
        let live = watching ? try await liveConnection(id, approved: approved, environment: environment) : nil
        let connection: Connection
        if let live { connection = live }
        else { connection = try await Connection(approved: approved, environment: environment, proxy: false) }
        let source = Source(peer: peer.id, endpoint: peer.endpoint, root: root, approved: approved, environment: environment)
        var watch = TurnWatch(job: job.id, root: root, thread: id, client: client, after: job.attempt?.after, fileOnly: live == nil, queue: job.codexQueue,
                              matched: job.codexTurn, request: job.request)
        guard watching else {
            var ending: AgentJobs.SendEnding
            do { ending = try await watch.read(connection.rpc, recovering: true) ?? watch.lost(watch.matched == nil ? .unmatched : .unreadable) }
            catch { ending = watch.lost(to: error) }
            ending.called = watch.matched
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
                ending = try await watch.read(connection.rpc, recovering: true)
            }
        } catch {
            _ = await connection.close()
            return watch.lost(to: error)
        }
        _ = await connection.close()
        if let ending { return ending }
        return await file?.observe(watch, approved: approved, environment: environment) ?? watch.lost(.unreadable)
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
            do { try AgentJobs.claimSend(job, after: before ?? "start", root: root) }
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
                return await connection.closed(["job": .string(job.id), "status": .string("failed"), "effects": .string("unknown"),
                    "reason": .string("codex_unconfirmed"), "detail": .string(error.localizedDescription)])
            }
            var submitted = job
            submitted.codexQueue = queued
            var entry = AgentJobs.sent(submitted, prior: prior, accepted: true, turn: turn, root: root)
            entry.queuedID = queued.id
            entry.pickupBy = pickupBy.map(NativeTimestampFormat.fractionalZulu)
            entry.detail = queued.advice + " The job returns automatically."
            if AgentJobs.keep(job.id, store: AgentJobStore(dataRoot: root), { $0.codexQueue = queued }) == nil {
                entry.recordGap = "Queue confirmed but its receipt could not be saved."
            }
            let watch = TurnWatch(job: job.id, root: root, thread: threadID, client: client, after: before, fileOnly: queued.fileOnly,
                                  queue: queued)
            guard live != nil else {
                guard let file else {
                    entry.returnWatch = "unavailable"
                    entry.detail = "Queued. I can’t watch this thread. Check read_with before any follow-up."
                    await AgentJobs.endSend(job.id, root: root, .lost(.unreadable, said: nil, seen: nil,
                        "Codex queued the message, but there is no watchable session file. The outcome is unknown. Nothing was resent."))
                    return try await connection.closed(told(entry, "queued", effects: "occurred"))
                }
                await AgentJobs.watchSend(job, root: root, close: { file.cancel(); _ = await connection.close() }) {
                    await watch.listen(source, rpc: connection.rpc, file: file)
                    var cursor = watch
                    do { if let ending = try await cursor.read(connection.rpc) { return ending } }
                    catch { return cursor.lost(to: error) }
                    _ = await connection.close()
                    return await file.observe(cursor, approved: approved, environment: environment)
                }
                return try told(entry, "queued", effects: "occurred")
            }
            await AgentJobs.watchSend(job, root: root, close: {
                if let cleanup = await connection.close() {
                    ModuleLog.app("[codex] Return watch cleanup for %@: %@", job.id, cleanup)
                }
            }) {
                await watch.listen(source, rpc: connection.rpc, file: nil)
                return await observeReturn(watch, rpc: connection.rpc)
            }
            return try told(entry, "queued", effects: "occurred")
        } catch {
            _ = await connection.close()
            throw error
        }
    }

    private static func receivesReturnEvent(_ fields: Fields, thread: String) -> Bool {
        guard let params = fields["params"]?.objectValue, params["threadId"] == .string(thread) else { return false }
        switch fields["method"]?.stringValue {
        case "thread/status/changed", "thread/closed", "thread/archived", "thread/deleted", "turn/completed":
            return fields["id"] == nil
        case "item/tool/requestUserInput", "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
             "item/permissions/requestApproval":
            return params["turnId"] != nil
        default: return false
        }
    }

    private static func observeReturn(_ initial: TurnWatch, rpc: JobRPC, status: Fields? = nil,
                                      recovering: Bool = false) async -> AgentJobs.SendEnding {
        var watch = initial
        do { return try await observe(&watch, rpc: rpc, status: status, recovering: recovering) ?? watch.lost(.gone) }
        catch { return watch.lost(to: error) }
    }

    private static func observe(_ watch: inout TurnWatch, rpc: JobRPC, status: Fields?, recovering: Bool) async throws -> AgentJobs.SendEnding? {
        if let result = try await watch.read(rpc, recovering: recovering, status: status) { return result }
        for try await event in rpc.inbound {
            try Task.checkCancellation()
            let fields = event.objectValue ?? [:]
            let params = fields["params"]?.objectValue
            let status = params?["status"]?.objectValue
            if let result = try await watch.read(rpc, status: status, event: fields, forceSummary: event == .null) { return result }
            switch fields["method"]?.stringValue {
            case "thread/deleted", "thread/closed", "thread/archived": return nil
            case "thread/status/changed":
                if status?["type"] == .string("notLoaded") || status?["type"] == .string("systemError") { return nil }
            default: break
            }
        }
        return nil
    }

    private static let interruptedOutcome = JobOutcome.stopped("The Codex turn was interrupted.")

    static func awaitingEnd(_ turn: Fields) -> Bool {
        turn["status"] == .string("inProgress")
            || (turn["status"] == .string("interrupted") && turn["completedAt"]?.exactIntegerValue == nil)
    }

    private struct TurnWatch: Sendable {
        let job: String
        let root: URL
        let thread: String
        let client: String
        let after: String?
        let fileOnly: Bool
        var queue: AgentJob.CodexQueue?
        var matched: String?
        var request: JobPermissionRequest?
        var head: String?
        var unconfirmed = false
        var headReads = 0
        var summaryReads = 0
        var lastStatus = "unmatched"
        var timed = false
        var said: String?
        var seen: Date?

        func lost(_ why: AgentJob.Sight.Why) -> AgentJobs.SendEnding { .lost(Task.isCancelled ? nil : why, said: said, seen: seen) }

        func lost(to error: any Error) -> AgentJobs.SendEnding { .lost(to: error, said: said, seen: seen) }

        func listen(_ source: Source, rpc: JobRPC, file: ReturnFile?) async {
            let due = matched == nil && queue?.review == nil ? queue?.pickupBy : nil
            if let file {
                await AgentJobFlights.shared.observeCodex(job, source: source, pickupBy: due) { file.signals.refresh() }
            } else {
                await AgentJobFlights.shared.observeCodex(job, source: source, pickupBy: due) { rpc.requestTurnObservation() }
            }
        }

        mutating func read(_ rpc: JobRPC, recovering: Bool = false, status: Fields? = nil,
                           event: Fields = [:], forceSummary: Bool = false) async throws -> AgentJobs.SendEnding? {
            let ended = event["params"]?.objectValue?["turn"]?.objectValue
            let stopped = event["method"] == .string("turn/completed") && ended?["status"] == .string("interrupted")
                ? CodexSessions.identifier(ended?["id"]) : nil
            if let matched, stopped == matched {
                let changed = CodexSessions.changes(JSONValue.objectArray(ended?["items"])).recorded
                return AgentJobs.SendEnding(CodexSessions.interruptedOutcome, answer: said, changed: changed)
            }
            if !forceSummary, ended == nil, let matched, head == matched {
                headReads += 1
                if let current = try await CodexSessions.latest(thread, rpc: rpc),
                   current["id"] == .string(matched), CodexSessions.awaitingEnd(current) {
                    return try await observe(current, id: matched, items: [], status: status, event: event)
                }
            }
            var params: Fields = ["threadId": .string(thread), "limit": .int(1),
                "sortDirection": .string("desc"), "itemsView": .string("summary")]
            var cursors = Set<String>()
            let previous = forceSummary && matched == nil ? nil : head
            var newest: String?
            var match: (Fields, String, [Fields])?
            while true {
                summaryReads += 1
                let page = try await rpc.request("thread/turns/list", params)
                guard let rows = page.objectValue?["data"]?.arrayValue else { throw JobDoorFailure("Unreadable Codex turns.") }
                var reached = false
                for row in rows {
                    guard let turn = CodexSessions.historyTurn(row), let id = CodexSessions.identifier(turn["id"]), let items = turn["items"]?.arrayValue else {
                        throw JobDoorFailure("Incomplete Codex turn.")
                    }
                    if newest == nil { newest = id }
                    let events = items.compactMap(\.objectValue)
                    if matched.map({ $0 == id }) ?? CodexSessions.sent(client, in: events) {
                        guard match == nil else { throw LostSight(why: .ambiguous) }
                        match = (turn, id, events)
                    }
                    if id == previous || id == matched ?? after { reached = true; break }
                }
                let older = page.objectValue?["nextCursor"]?.nonblankString
                if let (turn, id, items) = match, reached || older == nil {
                    if stopped == id {
                        try await AgentJobs.liveProgress(job, root: root, turn: id, waiting: nil)
                        return AgentJobs.SendEnding(CodexSessions.interruptedOutcome, answer: CodexSessions.said(items), changed: CodexSessions.changes(items).recorded)
                    }
                    return try await observe(turn, id: id, items: items, status: id == newest ? status : nil, event: event)
                }
                if matched == nil, match == nil, cursors.isEmpty {
                    let due = queue?.review == nil && queue?.pickupBy.map { $0 <= Date() } == true
                    if previous == nil || due {
                        let pending: String?
                        do { pending = try await CodexSessions.pending(client, thread: thread, rpc: rpc) }
                        catch where !due { pending = nil }
                        try Task.checkCancellation()
                        if due, let expected = queue?.id {
                            let review: AgentJob.CodexQueue.Review = pending == expected ? .pending : .unconfirmed
                            queue?.review = review
                            await AgentJobFlights.shared.pickedUp(job, root: root)
                            try await AgentJobs.recordPickup(job, root: root, expected: expected, review: review)
                        }
                        if let pending {
                            if queue == nil {
                                let confirmed = AgentJob.CodexQueue(id: pending, fileOnly: fileOnly, pickupBy: nil)
                                queue = confirmed
                                try AgentJobStore(dataRoot: root).update(job) {
                                    guard !$0.state.isTerminal, $0.codexTurn == nil else { return }
                                    $0.codexQueue = confirmed
                                    $0.say(.note, nil)
                                }
                            }
                            head = newest
                            return nil
                        }
                    }
                }
                guard !reached, let next = older else {
                    guard !recovering, matched == nil else { throw LostSight(why: .unmatched) }
                    head = newest
                    return nil
                }
                guard cursors.insert(next).inserted else { throw JobDoorFailure("Codex repeated a turn cursor.") }
                params["cursor"] = .string(next)
                params["limit"] = .int(10)
            }
        }

        private mutating func observe(_ turn: Fields, id: String, items: [Fields], status: Fields?, event: Fields) async throws -> AgentJobs.SendEnding? {
            let open = CodexSessions.awaitingEnd(turn)
            lastStatus = turn["status"]?.stringValue ?? "unknown"
            seen = Date()
            said = CodexSessions.said(items) ?? said
            timed = turn["completedAt"]?.exactIntegerValue != nil
            let interrupted = open && turn["status"] == .string("interrupted")
            let waiting = open ? decision(turn: id, status: status, event: event) : nil
            if head == nil || matched != id || waiting != request || interrupted != unconfirmed {
                if matched == nil, queue?.pickupBy != nil { await AgentJobFlights.shared.pickedUp(job, root: root) }
                try await AgentJobs.liveProgress(job, root: root, turn: id, waiting: waiting, stopUnconfirmed: interrupted)
                matched = id
                request = waiting
                unconfirmed = interrupted
            }
            head = id
            if open { return nil }
            let changed = CodexSessions.changes(items).recorded
            switch turn["status"]?.stringValue {
            case "completed":
                guard CodexSessions.confirmedCompletion(turn) else { throw JobDoorFailure("Incomplete Codex turn ending.") }
                return AgentJobs.SendEnding(.finished, answer: items.reversed().lazy.compactMap(CodexSessions.finalAnswer).first, changed: changed)
            case "failed": return AgentJobs.SendEnding(.failed("The Codex turn failed."), answer: said, changed: changed)
            case "interrupted": return AgentJobs.SendEnding(CodexSessions.interruptedOutcome, answer: said, changed: changed)
            default: throw JobDoorFailure("Unrecognized Codex turn ending.")
            }
        }

        private func decision(turn: String, status: Fields?, event: Fields) -> JobPermissionRequest? {
            if let params = event["params"]?.objectValue, params["turnId"] == .string(turn),
               let method = event["method"]?.stringValue, method.hasSuffix("/requestApproval") || method == "item/tool/requestUserInput" {
                let questions = params["questions"]?.arrayValue?.compactMap { $0.objectValue?["question"]?.nonblankString }
                let title = method.hasSuffix("/requestApproval") ? "Waiting for approval in Codex." : "Waiting for input in Codex."
                let requestID = event["id"]?.stringValue ?? event["id"]?.exactIntegerValue.map { String($0) }
                let key = params["itemId"]?.nonblankString ?? requestID ?? turn
                let subject = questions.flatMap { try? ProviderToolResultPage.redactedText($0.joined(separator: "\n")) }.map { String($0.prefix(800)) }
                let generic = request.flatMap { $0.title == title && $0.id.hasPrefix("status-") && (subject ?? "").isEmpty ? $0.id : nil }
                return .init(id: generic ?? SHA256Hex.of(utf8: turn + ":" + key), title: title, subject: subject, theirs: [.subject])
            }
            guard let status, status["type"] == .string("active"), let flags = status["activeFlags"]?.arrayValue else { return request }
            let approval = flags.contains(.string("waitingOnApproval"))
            guard approval || flags.contains(.string("waitingOnUserInput")) else { return nil }
            let title = approval ? "Waiting for approval in Codex." : "Waiting for input in Codex."
            if request?.title == title { return request }
            return .init(id: "status-" + UUID().uuidString.lowercased(), title: title, subject: nil, theirs: [])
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
        if let last, last["status"] != .string("completed"),
           last["status"] == .string("inProgress") || last["completedAt"]?.exactIntegerValue == nil {
            throw JobRefusal("Codex has no confirmed end for the latest turn. Let its client finish. No message sent.")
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
              let id = row["id"]?.nonblankString else { throw JobDoorFailure("Codex did not confirm this submission. Check client_id before retrying.") }
        return id
    }

    private static func withdraw(_ client: String, thread: String, rpc: JobRPC) async throws -> Fields {
        guard let id = try await pending(client, thread: thread, rpc: rpc) else {
            throw JobRefusal("No matching pending message on this queue page. It may already have started. Read its client_id.")
        }
        let result = try await rpc.request("thread/queue/delete", ["threadId": .string(thread), "queuedSubmissionId": .string(id)])
        guard result.objectValue?["deleted"] == .bool(true) else { throw JobDoorFailure("Withdrawal was not confirmed. Check the thread.") }
        return try told(CodexStopped(thread: thread, stopped: true, queuedID: id), "withdrawn", effects: "occurred")
    }

    private static func latest(_ thread: String, rpc: JobRPC, items: Bool = false) async throws -> Fields? {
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
            guard !job.state.isTerminal, case .codex(let target)? = job.send, target == thread, let client = job.attempt?.id, clients.contains(client),
                  turn == nil || job.codexTurn == nil || job.codexTurn == turn else { return nil }
            return (job, client)
        }
    }

    private static func clients(of turn: Fields?) -> Set<String> {
        Set((turn?["items"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["type"] == .string("userMessage") }
            .compactMap { identifier($0["clientId"]) })
    }

    private static func stopSends(thread: String, clients: Set<String>, root: URL, by asker: AgentJob.Attempt.Asker,
                                  interrupted: String? = nil, words: String? = nil) async {
        let store = AgentJobStore(dataRoot: root)
        do {
            for (job, client) in try sends(thread, clients: clients, turn: interrupted, store: store) {
                if let interrupted {
                    try await AgentJobs.liveProgress(job.id, root: root, turn: interrupted, waiting: nil)
                    await AgentJobs.endSend(job.id, root: root, AgentJobs.SendEnding(interruptedOutcome, answer: words))
                } else {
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
              row["id"] == .string(turnID), row["status"] == .string("inProgress") else {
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
        let ended = check.map { $0["id"] == .string(turnID) && $0["status"] == .string("interrupted") && !awaitingEnd($0) } ?? false
        if ended, let items = check?["items"]?.arrayValue {
            await stopSends(thread: thread, clients: clients(of: check), root: root, by: asker, interrupted: turnID,
                            words: said(items.compactMap(\.objectValue)))
        }
        return try told(CodexStopped(thread: thread, stopped: ended, turn: turnID), ended ? "stopped" : "interrupt_requested", effects: "occurred")
    }
}
