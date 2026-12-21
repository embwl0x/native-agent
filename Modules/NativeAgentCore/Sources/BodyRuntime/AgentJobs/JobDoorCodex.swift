import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `JobDoorCodex.swift` | Start or resume an exact Codex thread under the job envelope and match its answer to the admitted turn |

actor JobRPC {
    let process: AgentLineProcess
    nonisolated let inbound: AsyncThrowingStream<JSONValue, Error>
    private let incoming: AsyncThrowingStream<JSONValue, Error>.Continuation
    private let notificationFilter: (@Sendable ([String: JSONValue]) -> Bool)?
    private var next: Int64 = 0
    private var pending: [Int64: ContinuationOnce<Result<JSONValue, Error>>] = [:]
    private var closed: (any Error)?
    private(set) var turnStartID: Int64?

    init(_ process: AgentLineProcess, notificationFilter: (@Sendable ([String: JSONValue]) -> Bool)? = nil) {
        self.process = process
        self.notificationFilter = notificationFilter
        let pair = AsyncThrowingStream<JSONValue, Error>.makeStream(
            bufferingPolicy: notificationFilter == nil ? .unbounded : .bufferingOldest(64))
        inbound = pair.stream
        incoming = pair.continuation
    }

    nonisolated func requestTurnObservation() { incoming.yield(.null) }

    func pump() async {
        var ending: any Error = JobDoorFailure("its app-server closed its output")
        do {
            for try await message in process.lines {
                guard let fields = message.objectValue else { throw JobDoorFailure("its app-server wrote a message that is not an object") }
                if fields["method"]?.stringValue != nil {
                    if notificationFilter?(fields) != false, case .dropped = incoming.yield(message) {
                        throw JobDoorFailure("The app-server sent more session events than could be held.")
                    }
                    continue
                }
                guard case .int(let id)? = fields["id"], let waiting = pending.removeValue(forKey: id) else { continue }
                if let error = fields["error"]?.objectValue {
                    if turnStartID == id { turnStartID = nil }
                    let code: String = if case .int(let code)? = error["code"] { " (\(code))" } else { "" }
                    waiting.resume(.failure(JobDoorFailure((error["message"]?.stringValue ?? "an error with no message") + code)))
                } else if let result = fields["result"] { waiting.resume(.success(result)) }
                else { waiting.resume(.failure(JobDoorFailure("App-server response \(id) has neither result nor error. The outcome is unconfirmed."))) }
            }
        } catch { ending = error }
        closed = ending
        let unanswered = JobDoorFailure("\(ending.localizedDescription). The remote request outcome is unconfirmed.")
        for waiting in pending.values { waiting.resume(.failure(unanswered)) }
        pending.removeAll()
        await process.closeInput()
        incoming.finish(throwing: ending)
    }

    func connectionLost(after error: any Error) -> Bool {
        closed != nil || error is AgentPipePartialWrite || (error as? AgentACPClient.Failure) == .interrupted
    }

    func request(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        try Task.checkCancellation()
        if let closed { throw closed }
        guard next < Int64.max else { throw JobDoorFailure("its app-server request identifiers are exhausted") }
        next += 1
        let id = next
        let message = JSONValue.object(["id": .int(id), "method": .string(method), "params": .object(params)])
        let result = ContinuationOnce<Result<JSONValue, Error>>()
        pending[id] = result
        defer { pending.removeValue(forKey: id) }
        if method == "turn/start" { turnStartID = id }
        do { try await process.send(message) } catch {
            if turnStartID == id { turnStartID = nil }
            result.resume(.failure(error))
        }
        return try await result.wait(cancellingWith: .failure(CancellationError())).get()
    }

    func interrupt(thread: String, turn: String) async throws {
        guard next < Int64.max else { throw JobDoorFailure("its app-server request identifiers are exhausted") }
        next += 1
        try await process.interrupt(.object(["id": .int(next), "method": .string("turn/interrupt"),
                                             "params": .object(["threadId": .string(thread), "turnId": .string(turn)])]))
    }

    func notify(_ method: String) async throws {
        try await process.send(.object(["method": .string(method), "params": .object([:])]))
    }

    func initialize(sessionAccess: Bool) async throws {
        var fields: [String: JSONValue] = ["clientInfo": .object(["name": .string("nativeagent"), "title": .string("NativeAgent"),
                                                                 "version": .string("1")])]
        if sessionAccess { fields["capabilities"] = .object(["experimentalApi": .bool(true)]) }
        _ = try await request("initialize", fields)
        try await notify("initialized")
    }

    func respond(_ id: JSONValue, _ answer: Result<JSONValue, JobDoorFailure>, code: Int64 = -32601) async throws {
        switch answer {
        case .success(let result): try await process.send(.object(["id": id, "result": result]))
        case .failure(let failure):
            try await process.send(.object(["id": id, "error": .object(["code": .int(code), "message": .string(failure.message)])]))
        }
    }
}

struct CodexJobDoor: JobRunner {
    let dataRoot: URL
    let live = JobDoorLive()
    static let door = "codex-app-server"

    func serves(_ contact: AgentPeerContact) -> Bool {
        contact.transport == .mcpHost && contact.ability == nil && JobDoors.flags(contact) == .codex
    }

    func start(_ job: JobStart) async throws -> AsyncThrowingStream<JobEvent, Error> { try await open(job, resuming: nil) }

    func resume(_ job: JobStart, session: String) async throws -> AsyncThrowingStream<JobEvent, Error> { try await open(job, resuming: session) }

    func cancel(session: String) async throws { await live.stop(Self.door + ":" + session) }

    private func open(_ job: JobStart, resuming: String?) async throws -> AsyncThrowingStream<JobEvent, Error> {
        try await JobDoors.openProcess(job, resuming: resuming, dataRoot: dataRoot,
            arguments: { ["app-server"] }, startFailure: "'s app-server could not start", drive: drive)
    }

    private func drive(_ job: JobStart, resuming: String?, process: AgentLineProcess, folder defaultFolder: URL, record: JobDoors.Record, out: JobDoorOut,
                       run: JobDoorRun) async {
        let name = job.contact.name
        let rpc = JobRPC(process)
        let pump = Task { await rpc.pump() }
        var changes: [String: [String]] = [:]
        var thread: String?, turn: String?, model: String?, report: String?
        var outcome: JobOutcome?
        do {
            let target = resuming ?? record.codexThread
            try await rpc.initialize(sessionAccess: record.codexThread != nil)
            var selectedFolder = defaultFolder
            if let requested = record.codexThread {
                guard target == requested else { throw JobDoorFailure("The saved Codex thread changed. No message sent.") }
                let saved = try await CodexSessions.available(requested, rpc: rpc)
                let oldBridge = dataRoot.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("workspace/agent-bridge-runs/codex")
                let fromBridge = saved["source"] == .string("exec") && saved["cwd"] == .string(oldBridge.path)
                if job.folder == nil, !fromBridge {
                    guard let place = try await AgentJobs.place(saved["cwd"], dataRoot: dataRoot).get() else {
                        throw JobDoorFailure("This thread has no checked working folder. No message sent.")
                    }
                    selectedFolder = URL(fileURLWithPath: place.path, isDirectory: true)
                }
            }
            let folder = selectedFolder
            var bounds: [String: JSONValue] = ["cwd": .string(folder.path), "sandbox": .string(job.envelope.writes ? "workspace-write" : "read-only"),
                                               "approvalPolicy": .string("on-request"), "approvalsReviewer": .string("user")]
            if let target {
                bounds["threadId"] = .string(target)
                bounds["excludeTurns"] = .bool(true)
            }
            let opened = try await rpc.request(target == nil ? "thread/start" : "thread/resume", bounds)
            guard let id = opened.objectValue?["thread"]?.objectValue?["id"]?.stringValue, !id.isEmpty,
                  target == nil || target == id else {
                throw JobDoorFailure("Codex did not open the requested thread. No message sent.")
            }
            thread = id
            try job.handle(id)
            model = opened.objectValue?["model"]?.stringValue
            out.send(.started(session: id))
            await live.hold(Self.door + ":" + id, run)
            let brief = resuming == nil ? job.brief : JobDoors.resumed(job.brief)
            let begun = try await rpc.request("turn/start", ["threadId": .string(id),
                "input": .array([.object(["type": .string("text"), "text": .string(brief)])]),
                "sandboxPolicy": Self.sandbox(job.envelope, folder: folder), "approvalPolicy": .string("on-request"),
                "approvalsReviewer": .string("user")])
            guard let turnID = begun.objectValue?["turn"]?.objectValue?["id"]?.stringValue, !turnID.isEmpty else {
                throw JobDoorFailure("The app-server returned no turn ID.")
            }
            turn = turnID
            try AgentJobStore(dataRoot: dataRoot).update(job.job) { held in
                held.codexThread = id
                held.codexTurn = turnID
            }
            out.send(.working(note: "Working in \(folder.path)."))
            for try await message in rpc.inbound {
                let fields = message.objectValue ?? [:]
                let method = fields["method"]?.stringValue ?? ""
                let params = fields["params"]?.objectValue ?? [:]
                if let owner = params["threadId"]?.stringValue, owner != id {
                    if let asked = fields["id"] { try await rpc.respond(asked, .failure(JobDoorFailure("Wrong Codex thread."))) }
                    continue
                }
                if let owner = params["turnId"]?.stringValue, owner != turnID {
                    if let asked = fields["id"] { try await rpc.respond(asked, .failure(JobDoorFailure("Wrong Codex turn."))) }
                    continue
                }
                if let asked = fields["id"] {
                    let touched = params["itemId"]?.stringValue.flatMap { changes[$0] } ?? []
                    try run.startAsk(asked) {
                        await answer(method, id: asked, params: params, touched: touched, rpc: rpc, job: job, record: record, folder: folder, out: out)
                    }
                    continue
                }
                let item = params["item"]?.objectValue ?? [:]
                switch method {
                case "item/started", "item/completed":
                    if item["type"]?.stringValue == "fileChange", let itemID = item["id"]?.stringValue {
                        changes[itemID] = (item["changes"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }
                    }
                    if method == "item/completed", params["turnId"] == .string(turnID),
                       let text = CodexSessions.finalAnswer(item) { report = text }
                    if method == "item/started", let note = Self.note(item) { out.send(.working(note: note)) }
                case "error" where params["willRetry"]?.boolValue == false:
                    let said = params["error"]?.objectValue?["message"]?.stringValue ?? "an error with no message"
                    out.send(.working(note: "\(name) reported: " + said))
                case "turn/completed":
                    let ended = params["turn"]?.objectValue ?? [:]
                    guard ended["id"]?.stringValue == turnID else { continue }
                    switch ended["status"]?.stringValue {
                    case "completed"?: outcome = .finished
                    case "interrupted"?: outcome = .stopped("\(name) interrupted its turn")
                    default:
                        let why = ended["error"]?.objectValue?["message"]?.stringValue ?? "its turn ended \(ended["status"]?.stringValue ?? "with no status")"
                        outcome = .failed(why)
                    }
                default: break
                }
                if outcome != nil { break }
            }
        } catch is CancellationError {
        } catch {
            outcome = .failed("\(name)'s app-server: \(error.localizedDescription)")
        }
        await run.cancelAndJoinAsks()
        guard !Task.isCancelled else {
            if let thread, await rpc.turnStartID != nil {
                do {
                    guard let turn else { throw JobDoorFailure("No turn ID arrived before Stop.") }
                    try await rpc.interrupt(thread: thread, turn: turn)
                }
                catch {
                    RepairOwed.owe(dataRoot, id: job.job + ":interrupt", kind: .message, operation: "agent.job:" + job.job + ":interrupt",
                        owner: name, words: "Job \(job.job)'s interrupt is unconfirmed: \(error.localizedDescription)",
                        lever: "Inspect its remote thread before resuming work.")
                }
            }
            return await JobDoors.stopCancelledProcess(process, job: job, dataRoot: dataRoot, live: live,
                                                       key: thread.map { Self.door + ":" + $0 }, run: run, out: out, pump: pump)
        }
        await JobDoors.finishProcess(process, job: job, since: record.startedAt, outcome: outcome ?? .failed("its app-server ended before its turn did"),
                                     report: report, model: model, live: live, key: thread.map { Self.door + ":" + $0 }, run: run, out: out, pump: pump)
    }

    static func sandbox(_ envelope: AgentJob.Envelope, folder: URL) -> JSONValue {
        guard envelope.writes else { return .object(["type": .string("readOnly"), "networkAccess": .bool(envelope.network)]) }
        return .object(["type": .string("workspaceWrite"), "writableRoots": .array([.string(folder.path)]), "networkAccess": .bool(envelope.network),
                        "excludeSlashTmp": .bool(true), "excludeTmpdirEnvVar": .bool(true)])
    }

    static func note(_ item: [String: JSONValue]) -> String? {
        switch item["type"]?.stringValue {
        case "commandExecution"?: return "Running: " + String((item["command"]?.stringValue ?? "a command").prefix(160))
        case "fileChange"?:
            let paths = (item["changes"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }
            return "Changing " + (paths.isEmpty ? "files" : paths.prefix(3).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "))
        case "webSearch"?: return "Searching the web: " + String((item["query"]?.stringValue ?? "").prefix(120))
        case "mcpToolCall"?: return "Using " + (item["server"]?.stringValue ?? "a tool server") + "." + (item["tool"]?.stringValue ?? "tool")
        default: return nil
        }
    }

    private func answer(_ method: String, id: JSONValue, params: [String: JSONValue], touched: [String], rpc: JobRPC, job: JobStart,
                        record: JobDoors.Record, folder: URL, out: JobDoorOut) async {
        var verdict: AgentACPClient.PermissionVerdict?
        func decide(_ ask: JobAsk) async -> Bool {
            let decision = await JobDoorBroker.verdict(ask, job: job, record: record, cwd: folder, out: out, dataRoot: dataRoot)
            verdict = decision
            return decision.allowed
        }
        let request = JSONValue.object(params)
        let reply: Result<JSONValue, JobDoorFailure>
        var code: Int64 = -32601
        switch method {
        case "item/commandExecution/requestApproval":
            let ask: JobAsk
            if let host = params["networkApprovalContext"]?.objectValue?["host"]?.stringValue {
                ask = JobAsk(kind: .network, paths: [], title: "reach \(host)", request: request)
            } else {
                let command = String((params["command"]?.stringValue ?? "a command").prefix(200))
                ask = JobAsk(kind: .other, paths: [], title: "run \(command) outside its sandbox", request: request)
            }
            reply = .success(.object(["decision": .string(await decide(ask) ? "accept" : "decline")]))
        case "item/fileChange/requestApproval":
            let paths = touched + (params["grantRoot"]?.stringValue.map { [$0] } ?? [])
            let shown = paths.isEmpty ? "files it did not name" : paths.prefix(3).joined(separator: ", ")
            reply = .success(.object(["decision": .string(await decide(JobAsk(kind: .write, paths: paths, title: "change \(shown)",
                                                                                request: request)) ? "accept" : "decline")]))
        case "item/permissions/requestApproval":
            let wanted = params["permissions"]?.objectValue ?? [:]
            let files = wanted["fileSystem"]?.objectValue ?? [:]
            let writes = (files["write"]?.arrayValue ?? []).compactMap(\.stringValue)
            let network = wanted["network"]?.objectValue?["enabled"]?.boolValue == true
            let plain = (files["entries"]?.arrayValue ?? []).isEmpty && (files["read"]?.arrayValue ?? []).isEmpty
            let ask: JobAsk = switch (writes.isEmpty, network, plain) {
            case (true, true, true): JobAsk(kind: .network, paths: [], title: "use the network", request: request)
            case (false, false, true): JobAsk(kind: .write, paths: writes, title: "write in " + writes.prefix(3).joined(separator: ", "), request: request)
            default: JobAsk(kind: .other, paths: writes, title: "widen its sandbox", request: request)
            }
            let granted = await decide(ask)
            reply = .success(.object(["permissions": granted ? .object(wanted) : .object([:]), "scope": .string("turn")]))
        case "mcpServer/elicitation/request":
            reply = .success(.object(["action": .string("decline"), "content": .null, "_meta": .null]))
        case "item/tool/call":
            reply = .success(.object(["contentItems": .array([.object(["type": .string("inputText"),
                "text": .string("No client tools are offered during a job. Use your own tools, or say what blocked you in your final answer.")])]),
                "success": .bool(false)]))
        case "item/tool/requestUserInput":
            code = -32001
            reply = .failure(JobDoorFailure("Nobody answers questions during a job. Decide, and say in your final answer what you assumed."))
        default:
            reply = .failure(JobDoorFailure("This client does not offer \(method)."))
        }
        do { try await AgentACPApproval.sendReply(verdict) { try await rpc.respond(id, reply, code: code) } }
        catch is CancellationError where Task.isCancelled { return }
        catch { out.fail(JobDoorFailure("Its request \(method) could not be answered: \(error.localizedDescription).")) }
    }
}
