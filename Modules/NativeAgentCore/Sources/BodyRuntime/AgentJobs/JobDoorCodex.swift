import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `JobDoorCodex.swift` | Start an exact Codex thread under the job envelope with the attempt's id on its message, find an earlier attempt by its saved turn or that id, and match an answer or a confirmed interruption to the admitted turn |

actor JobRPC {
    let process: AgentLineProcess
    nonisolated let inbound: AsyncThrowingStream<JSONValue, Error>
    private let incoming: AsyncThrowingStream<JSONValue, Error>.Continuation
    private let notificationFilter: (@Sendable ([String: JSONValue]) -> Bool)?
    private var watching: (threads: Set<String>, signal: AsyncStream<Void>.Continuation)?
    private var ended = Set<[String]>()
    private var completions: [[String]: CodexSessions.Fields] = [:]

    func completion(thread: String, turn: String, item: String) -> CodexSessions.Fields? {
        completions[[thread, turn, item]]
    }

    private func remember(_ method: String, _ params: CodexSessions.Fields) {
        guard let thread = params["threadId"]?.nonblankString else { return }
        if method == "turn/completed", let turn = params["turn"]?.objectValue?["id"]?.nonblankString {
            ended.insert([thread, turn])
        }
        guard method == "item/completed", let turn = params["turnId"]?.nonblankString,
              watching?.threads.contains(thread) == true || ended.contains([thread, turn]),
              let item = params["item"]?.objectValue, item["type"] == .string("commandExecution"),
              let id = item["id"]?.nonblankString else { return }
        completions[[thread, turn, id]] = item
    }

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

    func follow(_ threads: Set<String>, on signal: AsyncStream<Void>.Continuation?) {
        watching = signal.map { (threads, $0) }
        if closed != nil { signal?.finish() }
    }

    func pump() async {
        var ending: any Error = JobDoorFailure("its app-server closed its output")
        do {
            for try await message in process.lines {
                guard let fields = message.objectValue else { throw JobDoorFailure("its app-server wrote a message that is not an object") }
                if let method = fields["method"]?.stringValue {
                    if fields["id"] == nil, let params = fields["params"]?.objectValue { remember(method, params) }
                    if let watching, let thread = fields["params"]?.objectValue?["threadId"]?.stringValue,
                       watching.threads.contains(thread) {
                        if fields["id"] == nil {
                            if method == "turn/completed" || method == "thread/status/changed" || method == "item/completed" {
                                watching.signal.yield()
                            }
                        } else if notificationFilter == nil, let id = fields["id"] {
                            try await respond(id, .failure(JobDoorFailure("This helper cannot ask outside its commissioned turn.")))
                        }
                        continue
                    }
                    if notificationFilter?(fields) != false, case .dropped = incoming.yield(message) {
                        throw JobDoorFailure("The app-server sent more session events than could be held.")
                    }
                    continue
                }
                guard case .int(let id)? = fields["id"], let waiting = pending.removeValue(forKey: id) else { continue }
                if let error = fields["error"]?.objectValue {
                    if turnStartID == id { turnStartID = nil }
                    let code: String = if case .int(let code)? = error["code"] { " (\(code))" } else { "" }
                    waiting.resume(.failure(JobDoorFailure((error["message"]?.stringValue ?? "an error with no message") + code,
                        isRefusedRequest: error["code"] == .int(-32600) || error["code"] == .int(-32601))))
                } else if let result = fields["result"] { waiting.resume(.success(result)) }
                else { waiting.resume(.failure(JobDoorFailure("App-server response \(id) has neither result nor error. The outcome is unconfirmed."))) }
            }
        } catch { ending = error }
        closed = ending
        watching?.signal.finish()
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

    func notify(_ method: String) async throws {
        try await process.send(.object(["method": .string(method), "params": .object([:])]))
    }

    func initialize() async throws {
        _ = try await request("initialize", ["clientInfo": .object(["name": .string("nativeagent"), "title": .string("NativeAgent"),
                                                                    "version": .string("1")]),
                                             "capabilities": .object(["experimentalApi": .bool(true)])])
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

    func serves(_ contact: AgentPeerContact) -> Bool {
        contact.transport == .mcpHost && contact.ability == nil && JobDoors.flags(contact) == .codex
    }

    func start(_ job: JobStart) async throws -> JobRun {
        if job.attempt.earlier?.interrupted == false { return JobDoors.recorded(job) }
        return try await JobDoors.openProcess(job, dataRoot: dataRoot, arguments: ["app-server"], startFailure: "'s app-server could not start") {
            await drive(job, process: $0, folder: $1, out: $2, run: $3)
        }
    }

    private func drive(_ job: JobStart, process: AgentLineProcess, folder defaultFolder: URL, out: JobDoorOut, run: JobDoorRun) async {
        let name = job.contact.name
        let rpc = JobRPC(process)
        let pump = Task { await rpc.pump() }
        var children = CodexSessions.Children()
        var changes: [String: [String]] = [:]
        var model: String?, report: String?, said: [CodexSessions.Fields] = []
        var outcome: JobOutcome?, theirs = false, turning: String?
        var cause = "its app-server ended before its turn did"
        do {
            let target = job.session ?? job.codexThread
            try await rpc.initialize()
            var selectedFolder = defaultFolder
            var after = "start"
            if let requested = job.codexThread {
                guard target == requested else { throw JobDoorFailure("The saved Codex thread changed. No message sent.") }
                let found = try await CodexSessions.available(requested, rpc: rpc)
                if job.attempt.earlier == nil { try CodexSessions.unmoved(found.latest, since: job.expects) }
                let saved = found.thread
                after = found.latest ?? after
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
            model = opened.objectValue?["model"]?.stringValue
            try run.leaving { try job.attempt.claim(after: after, session: id) }
            let begun = try await rpc.request("turn/start", ["threadId": .string(id), "clientUserMessageId": .string(job.attempt.id),
                "input": .array([.object(["type": .string("text"), "text": .string(job.attempt.words)])]),
                "sandboxPolicy": Self.sandbox(job.envelope, folder: folder), "approvalPolicy": .string("on-request"),
                "approvalsReviewer": .string("user")])
            guard let made = begun.objectValue?["turn"]?.objectValue?["id"]?.stringValue, !made.isEmpty else {
                throw JobDoorFailure("The app-server returned no turn ID.")
            }
            let turnID = made
            turning = made
            run.begun {
                _ = try? await rpc.request("turn/interrupt", ["threadId": .string(id), "turnId": .string(turnID)])
            }
            AgentJobs.keep(job.job, store: job.attempt.store) { held in
                held.codexThread = id
                held.sawCodexTurn(turnID, thread: id, at: Date())
            }
            out.send(.accepted)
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
                        await answer(method, id: asked, params: params, touched: touched, rpc: rpc, job: job, folder: folder, out: out, run: run)
                    }
                    continue
                }
                let item = params["item"]?.objectValue ?? [:]
                switch method {
                case "item/started", "item/completed":
                    if params["turnId"] == .string(turnID) { children.observe([item]) }
                    if item["type"]?.stringValue == "fileChange", let itemID = item["id"]?.stringValue {
                        changes[itemID] = (item["changes"]?.arrayValue ?? []).compactMap { $0.objectValue?["path"]?.stringValue }
                    }
                    if method == "item/completed", params["turnId"] == .string(turnID), item["type"] == .string("agentMessage") {
                        said.append(item)
                        if let text = CodexSessions.finalAnswer(item) { report = text }
                    }
                    if method == "item/started", let note = Self.note(item) { out.send(.working(note: note, theirs: true)) }
                case "error" where params["willRetry"]?.boolValue == false:
                    let said = params["error"]?.objectValue?["message"]?.stringValue ?? "an error with no message"
                    out.send(.working(note: "\(name) reported: " + said, theirs: true))
                case "turn/completed":
                    let ended = params["turn"]?.objectValue ?? [:]
                    guard ended["id"]?.stringValue == turnID else { continue }
                    let items = JSONValue.objectArray(ended["items"])
                    children.observe(items)
                    report = items.reversed().lazy.compactMap(CodexSessions.finalAnswer).first ?? report
                    let parent: JobOutcome
                    switch ended["status"]?.stringValue {
                    case "completed"?: parent = .finished
                    case "interrupted"?:
                        parent = run.halted ? .interrupted("\(name) confirmed its turn was interrupted.") : .stopped("\(name) interrupted its turn")
                    case "failed"?:
                        let said = ended["error"]?.objectValue?["message"]?.stringValue
                        parent = .failed(said ?? "its turn ended \(ended["status"]?.stringValue ?? "with no status")")
                        theirs = said != nil
                    default: throw LostSight(why: .unreadable)
                    }
                    let ending = AgentJobs.SendEnding(parent, answer: report, called: turnID)
                    let joined = try await children.joined(ending, thread: id, rpc: rpc, job: job.job, root: dataRoot)
                    outcome = joined.outcome
                    if parent == .finished, joined.partial { said.removeAll() }
                default: break
                }
                if outcome != nil { break }
            }
        } catch { cause = error.localizedDescription }
        let starting = await rpc.turnStartID != nil
        await run.cancelAndJoinAsks()
        await JobDoors.finishProcess(process, job: job,
            outcome: outcome ?? JobDoors.unended(cause, job: job, run: run, refused: turning == nil && !starting),
            theirs: theirs, report: report, said: CodexSessions.said(said) ?? report, model: model, out: out, pump: pump)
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
                        folder: URL, out: JobDoorOut, run: JobDoorRun) async {
        var verdict: AgentACPClient.PermissionVerdict?
        func decide(_ ask: JobAsk) async -> Bool {
            let decision = await JobDoorBroker.verdict(ask, job: job, cwd: folder, out: out, run: run, dataRoot: dataRoot)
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
        catch { run.fail(JobDoorFailure("Its request \(method) could not be answered: \(error.localizedDescription).")) }
    }
}
