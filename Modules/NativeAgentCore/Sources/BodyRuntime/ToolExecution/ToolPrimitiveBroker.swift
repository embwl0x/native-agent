import Darwin
import Dispatch
import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import DeskCore
import Network
import ProviderRouting
import MacNerves
// Blueprint: | `ToolPrimitiveBroker.swift` | Primitive dispatch and resource settlement |

actor ToolPrimitiveBroker {
    static let readOperations = Set(AuthoredToolEffects.primitiveCapabilities.compactMap { $0.value.contains(.safeRead) ? $0.key : nil })
    static let operations = Set(AuthoredToolEffects.primitiveCapabilities.keys.filter { $0.hasPrefix("network.") || $0.hasPrefix("program.") })
        .union(["model.call", "fetch", "screen.watch", MacAXQuery.operation]).union(OwnedProgramRunner.layeredHostPrimitives)
        .union(frameOperations).union(AuthoredToolEffects.handOperations)
    static let frameOperations: Set<String> = ["screen.next", "frame.read"]
    static let setCookieField = "_set_cookie"
    /// Reading or ending a program it started: inside its admitted start, no ledger row of its own. A send is an effect and is recorded as one.
    static let programOperations: Set<String> = ["program.receive", "program.close"]
    static let streamOpenOperations: Set<String> = ["network.websocket.open", "fetch.sse.open"]
    final class StreamRun: Sendable {
        let active = Mutex(true)
        let drainID: String?
        init(wake: JSONValue? = nil) {
            let fields = wake?.objectValue
            drainID = fields?["signal"] == .string("held") ? fields?["id"]?.stringValue : nil
        }
    }
    static func readOnly(_ operation: String, _ arguments: JSONValue) -> Bool {
        if operation == "model.call" {
            let tools = Parts.fields(arguments)["tools"]
            return tools == nil || tools == .array([])
        }
        return AuthoredToolEffects.primitiveEffect(operation, arguments: arguments).capabilities.contains(.safeRead)
    }
    let permissions: Set<PartReachGrant>
    let readPaths: [String]
    let abilityID: String
    let dataRoot: URL
    let held: AbilityStore?
    var connections: [String: NWConnection] = [:]
    var listeners: [String: NWListener] = [:]
    let queue = DispatchQueue(label: "nativeagent.authored.network")
    /// One ordered buffer owns unread arrivals; retain only one unread connection piece and repeat terminal evidence.
    var inbox: [String: [Arrival]] = [:]
    var ended: [String: Arrival] = [:]
    final class Read {
        let done = ScopedWaiter()
        var result: Result<Arrival, Error>?
    }
    var readers: [String: (token: Int, read: Read)] = [:]

    func complete(_ read: Read, _ result: Result<Arrival, Error>) {
        read.result = result
        read.done.resume()
    }
    var reads = 0, running = 0
    var drained: Set<String> = []
    var pumping: Set<String> = []

    enum Arrival: Sendable {
        case bytes(Data, stream: String?, eof: Bool), exit(Int32), accepted(String), failed(any Error)
        var ends: Bool {
            switch self {
            case .bytes(_, _, let eof): eof
            case .exit, .failed: true
            case .accepted: false
            }
        }
    }
    private(set) var closed = false
    var lookups: [UUID: (once: ContinuationOnce<Result<[String], Error>>, fetch: Bool)] = [:]
    var fetches: [UUID: Task<Void, Never>] = [:]
    var fetchConnections: Set<String> = []
    var runStreams: [String: RunStream] = [:]
    let streamConnections = Mutex<[String: (run: StreamRun, connection: NWConnection)]?>([:])
    var streamObserver: (any NSObjectProtocol)?
    static let maxConnections = 8
    static let byteLimit = 4 * 1024 * 1024
    var watch: MacScreenWatch?
    private var watched: [JSONValue] = []
    private var abilityObserver: (any NSObjectProtocol)?
    var redactor = SecretRedactor()

    func anatomyRedactor() -> SecretRedactor { redactor }

    func anatomyRedactorIsCurrent(_ revision: Int) -> Bool { !closed && redactor.values.count == revision }

    func checkNotebook(_ value: Data) throws {
        guard redactor.whole(value) == value else {
            throw AbilityStore.notebookSecretFailure
        }
    }
    var hosts: [String: String] = [:]
    var streams: [String: SecretStream] = [:]
    var programs: [String: Program] = [:]

    final class Program {
        let process: ManagedProcess, input: FileHandle, path: String, identity: String
        let launched: ProcessTreeSnapshot, backlog: Backlog
        private(set) var ended = false
        /// Program exit must release its pending send.
        var sending: ((any Error) -> Void)?
        static let busy = SenseFailure(code: "busy", message: "Another send to this program is in progress.")
        static let gone = SenseFailure(code: "program_ended", message: "Program stdin is closed.", remedy: Repair.terminal(instruction: """
            This handle cannot accept more input. Inspect already returned output and effects before deciding whether new work needs program.start; do \
            not resend the previous input.
            """))
        init(process: ManagedProcess, input: FileHandle, path: String, identity: String, launched: ProcessTreeSnapshot, backlog: Backlog) {
            self.process = process; self.input = input; self.path = path; self.identity = identity
            self.launched = launched; self.backlog = backlog
        }
        /// Terminate the identity-checked launch tree like a shell; detached sessions have independent lifetime.
        func end() {
            ProcessTreeReaper.quiesceAndKill(ProcessTreeReaper.snapshot(rootPID: process.processIdentifier, retaining: launched))
            let failure = process.terminationError.map { SenseFailure(code: "termination_incomplete", message: $0) } ?? Self.gone
            closeInput(failure)
        }

        func closeInput(_ failure: SenseFailure = Program.gone) {
            guard !ended else { return }
            ended = true
            sending?(failure)
            sending = nil
            try? input.close()
        }

        final class Backlog: Sendable {
            private let state = Mutex((bytes: 0, over: false))
            func keep(_ count: Int, bound: Int) -> (keep: Bool, crossed: Bool) {
                state.withLock {
                    guard !$0.over else { return (false, false) }
                    $0.bytes += count
                    $0.over = $0.bytes > bound
                    return (!$0.over, $0.over)
                }
            }
            func read(_ count: Int) { state.withLock { $0.bytes -= count } }
        }
    }

    init(permissions: Set<PartReachGrant>, abilityID: String, dataRoot: URL, readPaths: [String], held: AbilityStore? = nil) {
        self.permissions = permissions
        self.readPaths = readPaths
        self.dataRoot = dataRoot
        self.abilityID = abilityID; self.held = held
    }

    func check(_ operation: String, arguments: JSONValue, run: StreamRun, fixtureOwnsStream: Bool = false) throws {
        try Task.checkCancellation()
        guard !closed, Self.operations.contains(operation), case .object(let args) = arguments else {
            if closed { throw CancellationError() }
            throw Self.inputFailure("invalid_primitive", field: "operation/arguments",
                accepted: "operation: \(Self.operations.sorted().joined(separator: ", ")); arguments: a JSON object")
        }
        if ["fetch", "fetch.sse.open", "network.receive", "network.accept", "network.send", "program.receive", "program.send"].contains(operation),
           args["wait"] != nil {
            throw Self.inputFailure("unsupported_wait", field: "wait", accepted: "omitted; cancel an unfinished operation explicitly")
        }
        if operation != "model.call", let name = Keyring.names(in: arguments).first(where: { !permissions.contains(.secret($0)) }) {
            throw Parts.revisionFailure("undeclared", "Declare reach.capabilities secret:\(name) to use {{secret:\(name)}} in ability \(abilityID).",
                id: abilityID)
        }
        if ["model.call", "fetch", "fetch.sse.open"].contains(operation), args["connector"] != nil {
            throw Self.inputFailure(
                "unsupported_connector_argument",
                field: "connector",
                accepted: "omitted",
                detail: operation == "model.call"
                    ? """
                    model.call takes no connector argument; remove it to use the run's admitted model or an existing \
                    routing surface.
                    """
                    : """
                    fetch takes no connector argument. Use {{secret:<name>}} where the key belongs and declare reach secret:<name>; \
                    an unsaved key is requested once on a card.
                    """)
        }
        if operation == MacAXQuery.operation {
            let query = try MacAXQuery(arguments)
            guard query.declaresApp(permissions) || permissions.contains(.flag(.screenWatch)) else { throw axQueryReachFailure(query) }
        } else if OwnedProgramRunner.layeredHostPrimitives.contains(operation) {
            try checkStream(operation, args: args, run: run, fixtureOwnsStream: fixtureOwnsStream)
        } else if operation.hasPrefix("program.") {
            guard permissions.contains(.flag(.shell)) else {
                throw Parts.revisionFailure("undeclared", "Declare reach.capabilities shell to call \(operation) in ability \(abilityID).", id: abilityID)
            }
            if operation == "program.start" { _ = try text(args, "command") }
        } else if operation.hasPrefix("screen.") || operation.hasPrefix("frame.") || operation.hasPrefix("hand.") {
            let reach: PartReachGrant.StaticFlag = operation.hasPrefix("hand.") ? .hands : .screenWatch
            guard permissions.contains(.flag(reach)) else {
                throw Parts.revisionFailure("undeclared", "Declare reach.capabilities \(reach.rawValue) to call \(operation) in ability \(abilityID).", id: abilityID)
            }
            if operation == "screen.watch" { _ = try MacScreenWatch.Request(args) }
            if operation.hasPrefix("hand."), let refusal = watch?.handRefusal { throw refusal }
        } else if operation == "model.call" || operation == "fetch" {
            // A fetch to this Mac's own loopback (a local agent's endpoint) is reached as localhost is, and its secret may go there as network.send's does.
            let reach: PartReachGrant.StaticFlag
            if operation == "model.call" {
                reach = .model
            } else {
                let url = try Self.destination(args)
                reach = NetworkAddress.loopback(Self.hostName(url)) ? .networkLocalhost : .networkPublic
            }
            try requireReach(reach, operation: operation)
        } else {
            guard !permissions.isDisjoint(with: [.flag(.network), .flag(.networkPublic), .flag(.networkLocalhost)]) else {
                throw denied("\(operation) has no declared network reach.",
                    "Declare network_localhost for loopback, network_public for public outbound connections, or network for inbound and outbound reach.")
            }
            if operation == "network.connect", args["path"] != nil {
                _ = try socketPath(args)
                guard args["host"] == nil, args["port"] == nil, args["tls"] == nil, args["transport"] == nil else {
                    throw Self.inputFailure("invalid_socket_arguments", field: "path", accepted: "{path: string}, without host, port, tls or transport")
                }
            } else if operation == "network.connect" || operation == "network.listen" {
                let local = NetworkAddress.loopback(try text(args, "host"))
                guard permissions.contains(.flag(.network)) || local && permissions.contains(.flag(.networkLocalhost))
                    || operation == "network.connect" && !local && permissions.contains(.flag(.networkPublic)) else {
                    throw denied("\(operation) host is outside the declared reach.", """
                        Declare network_localhost for loopback, network_public for public outbound connections, or network for listening beyond loopback; \
                        keep the reviewed version.
                        """)
                }
                _ = try port(args, zero: operation == "network.listen")
                guard !(args["transport"] == .string("udp") && args["tls"] == .bool(true)) else {
                    throw Self.inputFailure("invalid_tls_transport", field: "tls/transport", accepted: "tls:true over TCP, or transport:udp without tls:true")
                }
            }
        }
    }

    func perform(_ operation: String, arguments: JSONValue, run: StreamRun, host: any OwnedProgramToolHost,
                 profile: (any OwnedProgramHostProfile)? = nil, execution: OwnedProgramExecution,
                 openScreenWatch: (@Sendable (MacScreenWatch.Request, Bool) async throws -> MacScreenWatch)?) async throws -> JSONValue {
        try check(operation, arguments: arguments, run: run)
        let args = Parts.fields(arguments)
        if operation == MacAXQuery.operation {
            let query = try MacAXQuery(arguments)
            let context = execution.macOperation(dataRoot: dataRoot)
            do {
                return try await OperationWaitBudget.withDeadline(seconds: 2, budget: context.waitBudget) { budget in
                    var bounded = context
                    bounded.deadline = budget.deadline
                    return try await self.readAXQuery(query, context: bounded)
                }
            } catch is OperationWaitBudget.Exceeded {
                return MacAXQuery.status("withheld", "time_budget", truncated: true)
            }
        }
        if operation == "model.call" {
            if abilityID == DreamPart.id {
                guard let dream = execution.turn?[DreamPart.Key.self] else {
                    throw SenseFailure(code: "dream_needs_night", message: "The dream cycle needs the dream or REM owner's model route.")
                }
                guard NativeAgentSecretRedactor.secretPath(arguments) == nil else {
                    throw SenseFailure(code: "secret_in_input", message: "The dream cycle's model input carries a credential.")
                }
                do { return ToolHost.receipt(try await dream.judge(args), effects: "none") }
                catch let problem as PartCallError {
                    throw SenseFailure(code: problem.code == "bad_dream_policy" ? "validation_failed" : problem.code, message: problem.message)
                }
            }
            if abilityID == MindMemoryJudgment.DigestPart.id {
                guard let digest = execution.turn?[MindMemoryJudgment.DigestPart.Key.self] else {
                    throw SenseFailure(code: "digest_needs_moment", message: "The turn digest needs its recorded moment and Memory route.")
                }
                guard NativeAgentSecretRedactor.secretPath(arguments) == nil else {
                    throw SenseFailure(code: "secret_in_input", message: "The turn digest's model input carries a credential.")
                }
                do { return ToolHost.receipt(try await digest.judge(args), effects: "none") }
                catch let problem as PartCallError {
                    return ToolHost.failure("validation_failed", problem.message, effects: "none", execution: "not_run", status: "failed")
                }
            }
            return try await model(args, host: host, profile: profile, execution: execution)
        }
        if operation != "screen.watch", operation.hasPrefix("screen.") || operation.hasPrefix("frame.") || operation.hasPrefix("hand.") {
            guard let watch else { throw SenseFailure(code: "no_watch", message: "Call screen.watch({app}) before \(operation).") }
            switch operation {
            case "screen.next":
                let timeout: Double? = switch args["timeout"] { case .int(let n)?: Double(n); case .double(let n)?: n; default: nil }
                return try await watch.next(timeout: timeout)
            case "frame.read":
                guard case .int(let generation)? = args["watch"], case .int(let seq)? = args["seq"],
                      case .array(let queries)? = args["queries"] else {
                    throw Self.inputFailure("invalid_frame_read", field: "watch/seq/queries",
                        accepted: "integer watch and seq with an array of queries; call frame.read([...]) on the frame returned by screen.next()")
                }
                let read = try await watch.read(watch: Int(generation), seq: Int(seq), queries: queries)
                let scrub = redactor
                return read.mapStrings { scrub($0) }
            default: return try await watch.hand(String(operation.dropFirst("hand.".count)), args,
                context: execution.macOperation(dataRoot: dataRoot))
            }
        }
        if operation == "screen.watch" {
            guard let open = openScreenWatch else {
                throw SenseFailure(code: "unavailable", message: "screen.watch needs the app door of a conversation or wake run.")
            }
            let opened = try await open(try MacScreenWatch.Request(args), permissions.contains(.flag(.hands)))
            guard !closed else { opened.end("run_ended"); throw CancellationError() }
            endWatch("replaced")
            watch = opened
            // A changed/disabled part cannot keep watching under an earlier admission.
            let id = abilityID
            abilityObserver = NotificationCenter.default.observeSynchronously(for: AbilityStore.DidChange.self) { change in
                if URL(fileURLWithPath: change.path).lastPathComponent == id { opened.end("part_changed") }
            }
            return opened.opened
        }
        do {
            if OwnedProgramRunner.layeredHostPrimitives.contains(operation) {
                let budget = OperationWaitBudget(deadline: execution.deadline)
                guard let limit = try Self.streamTimeout(operation, args) else {
                    return try await stream(operation, args: args, run: run, opening: nil, budget: budget, execution: execution)
                }
                let opening = Self.streamOpenOperations.contains(operation) ? UUID().uuidString : nil
                do {
                    return try await OperationWaitBudget.withDeadline(seconds: limit, budget: budget) { budget in
                        try await self.stream(operation, args: args, run: run, opening: opening, budget: budget, execution: execution)
                    }
                } catch {
                    if let opening { endStream(opening) }
                    else if error is OperationWaitBudget.Exceeded, let id = args["id"]?.stringValue, runStreams[id]?.run === run { endStream(id) }
                    throw error
                }
            }
            if operation == "fetch" {
                let target = try Self.destination(args), host = Self.hostName(target).lowercased()
                let keys = ["url", "headers", "body", "multipart"]
                let sent = try await Keyring.values(Keyring.names(in: .object(args.filter { keys.contains($0.key) })), to: .host(host))
                let keep = args["keep"].map { $0.stringFields } ?? [:]
                guard args["keep"] == nil || !keep.isEmpty && keep.count == args["keep"]?.objectValue?.count && !sent.isEmpty
                        && keep.keys.allSatisfy({ Keyring.validName($0) && sent[$0] == nil }) else {
                    throw Self.inputFailure("invalid_keep", field: "keep", accepted: """
                        {<new secret name>: <dotted path into the JSON reply>} on a request that carries a granted {{secret:…}}; the value is \
                        kept for where that secret goes
                        """)
                }
                var answer = try await sendFetch(try await inserting(args, keys, to: .host(host)), to: target, execution: execution)
                if Parts.fields(answer)["status"] == .int(401), try await Keyring.renewed(sent, to: .host(host)) {
                    answer = try await sendFetch(try await inserting(args, keys, to: .host(host)), to: target, execution: execution)
                }
                guard !keep.isEmpty, case .object(var reply) = answer else { return answer }
                let cookies = reply.removeValue(forKey: Self.setCookieField)?.stringValue ?? ""
                let text = reply["body"]?.stringValue ?? ""
                var frames = (try? JSONValue.parse(Data(text.utf8))).map { [$0] } ?? []
                if frames.isEmpty {
                    frames = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n").compactMap { event in
                        let data = event.split(separator: "\n").filter { $0.hasPrefix("data:") }
                            .map { $0.dropFirst(5).drop(while: { $0 == " " }) }.joined(separator: "\n")
                        return try? JSONValue.parse(Data(data.utf8))
                    }
                }
                var kept: [String] = [], missing: [String] = []
                for (name, path) in keep.sorted(by: { $0.key < $1.key }) {
                    let cookie = path.hasPrefix("set-cookie.") ? NSRegularExpression.escapedPattern(for: String(path.dropFirst("set-cookie.".count))) : nil
                    let found = cookie.flatMap { name -> String? in
                        guard let set = try? NSRegularExpression(pattern: "(?:^|, )" + name + "=([^;,]*)") else { return nil }
                        return set.matches(in: cookies, range: NSRange(cookies.startIndex..., in: cookies))
                            .compactMap { Range($0.range(at: 1), in: cookies).map { String(cookies[$0]) } }.last(where: { !$0.isEmpty })
                    } ?? frames.lazy.compactMap { frame -> String? in
                        var at: JSONValue? = frame
                        for key in path.split(separator: ".") {
                            if let field = at?.objectValue?[String(key)] { at = field }
                            else if let index = Int(key), let items = at?.arrayValue, items.indices.contains(index) { at = items[index] }
                            else { at = nil }
                        }
                        return at?.stringValue
                    }.first
                    guard let value = found, !value.isEmpty else { missing.append(name); continue }
                    try await Keyring.keepEarned(name, value: value, by: sent.keys.sorted())
                    redactor.add([name: value])
                    kept.append(name)
                }
                let scrub = redactor
                reply = Parts.fields(JSONValue.object(reply).mapStrings { scrub($0) })
                reply["kept"] = .array(kept.map(JSONValue.string))
                if !missing.isEmpty {
                    reply["not_kept"] = .array(missing.map(JSONValue.string))
                    reply["body"] = nil
                    reply["body_base64"] = nil
                    reply["body_withheld"] = .string("keep found no text at its path, so the reply's values are withheld; body_shape shows where they are.")
                    func shape(_ value: JSONValue) -> JSONValue {
                        switch value {
                        case .object(let fields): .object(fields.mapValues(shape))
                        case .array(let items): .array(items.map(shape))
                        default: .string("…")
                        }
                    }
                    reply["body_shape"] = .array(frames.map(shape))
                }
                return .object(reply)
            }
            let buffered = held != nil && run.drainID != nil && run.drainID == args["id"]?.stringValue
            if operation.hasPrefix("program.") { return try await program(operation, args: args, buffered: buffered, host: host, execution: execution) }
            if operation == "network.receive" {
                return Self.networkReadback(try await receive(args, buffered: buffered, onActivity: execution.onActivity))
            }
            var given = args
            if operation == "network.send", given["text"] != nil {
                if !Keyring.names(in: .object(args)).isEmpty {
                    guard let host = hosts[try text(args, "id")] else {
                        throw denied(
                            "A secret needs an established TLS connection or admitted TCP loopback. Open one with network.connect before sending it.",
                                "Use network.connect with tls:true or an admitted loopback TCP host; send only on the id it returns.")
                    }
                    given = try await inserting(args, ["text"], to: .host(host))
                }
                given["base64"] = .string(try Self.outgoing(given).base64EncodedString())
            }
            let result = try await network(operation, args: given, buffered: buffered, onActivity: execution.onActivity)
            guard operation == "network.connect", case .string(let id)? = Parts.fields(result)["id"] else { return result }
            // A secret goes out only on a connection that established TLS, as the transport reports it (or to this Mac by host); udp carries none.
            if let host = args["host"]?.stringValue, args["transport"] != .string("udp"),
               connections[id]?.metadata(definition: NWProtocolTLS.definition) != nil || NetworkAddress.loopback(host) { hosts[id] = host.lowercased() }
            pump(id)
            return result
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            throw contextualFailure(error, operation: operation)
        }
    }

    func denied(_ detail: String, _ fix: String, code: String = "permission_denied") -> SenseFailure {
        SenseFailure(code: code, message: detail, remedy: Repair.remedy(owner: "ability \(abilityID)",
            nextCall: Parts.readCall(abilityID), tap: nil, instruction: fix
                + " Read this ability before revising its code or reach with ability.save and keeping the reviewed version."))
    }
    static func inputFailure(_ code: String, field: String, accepted: String, detail: String? = nil) -> ToolFailureError {
        ToolFailureError(detail ?? "\(field) must be \(accepted).", argumentPath: field, accepted: accepted, effects: .none,
            code: code, status: .refused, instruction: "Correct \(field) in this primitive call to match accepted.", recovery: .correctArguments)
    }

    func contextualFailure(_ error: Error, operation: String) -> Error {
        if let owned = error as? ToolFailureError {
            return ToolFailureError(redactor(owned.message), argumentPath: owned.argumentPath.map { redactor($0) }, accepted: owned.accepted.map { redactor(
                $0) }, effects: owned.effects,
                owner: owned.owner.map { redactor($0) }, nextCall: owned.nextCall.map { redactor($0) }, tap: owned.tap.map { redactor($0) },
                    personDecides: owned.personDecides,
                code: owned.code, status: owned.status, instruction: owned.instruction.map { redactor($0) }, recovery: owned.recovery)
        }
        let transport = error is URLError || error is NWError
        let code = (error as? Keyring.Refusal)?.code ?? (transport ? "network_transport_failed"
            : operation.hasPrefix("program.") ? "program_io_failed" : "primitive_execution_failed")
        var failure = (error as? SenseFailure) ?? SenseFailure(code: code, message: error.localizedDescription)
        failure.message = redactor(failure.message)
        if let remedy = failure.remedy { failure.remedy = remedy.mapStrings { redactor($0) } }
        else {
            let fix = transport ? "Check the target host, port, service and network access. "
                : operation.hasPrefix("program.") ? "Inspect the program's command, retained output and exit before further input. "
                    : "Apply the correction named in the failure. "
            failure.remedy = Repair.reconcile(instruction: fix + """
                Read ability \(abilityID)'s \(operation) call; revise its code or reach with ability.save and keep the reviewed version. Check external \
                state before repeating an operation with uncertain effects.
                """, nextCall: Parts.readCall(abilityID))
        }
        return failure
    }

    func begin() { running += 1 }

    @discardableResult func finish(run: StreamRun) -> [JSONValue] {
        cancelStreams(run)
        runStreams = runStreams.filter { $0.value.run !== run }
        guard held != nil else { return close() }
        running -= 1
        guard running == 0 else { return [] }
        for id in drained where hasBufferedOutput(id) { announce(id) }
        drained.removeAll()
        endWatch("run_ended")
        defer { watched = [] }
        return watched
    }

    func end(_ arguments: JSONValue) {
        if let id = Parts.fields(arguments)["id"]?.stringValue, programs[id] != nil { endProgram(id) }
    }

    /// Closing held reach must preserve admitted fetch ownership through its original transport settlement.
    @discardableResult func close() -> [JSONValue] {
        closed = true
        for lookup in lookups.values where !lookup.fetch { _ = lookup.once.resume(.failure(CancellationError())) }
        for (id, connection) in connections where !fetchConnections.contains(id) { connection.cancel() }
        for listener in listeners.values { listener.cancel() }
        for program in programs.values { program.end() }
        for waiting in readers.values { complete(waiting.read, .failure(CancellationError())) }
        connections = connections.filter { fetchConnections.contains($0.key) }
        runStreams.removeAll()
        invalidateStreams()
        stopObservingStreams()
        listeners.removeAll(); programs.removeAll(); readers.removeAll(); inbox.removeAll(); ended.removeAll()
        drained.removeAll()
        endWatch("run_ended")
        return watched
    }

    private func endWatch(_ reason: String) {
        guard let watch else { return }
        watch.end(reason)
        watched.append(watch.summary)
        if let abilityObserver { NotificationCenter.default.removeObserver(abilityObserver) }
        self.watch = nil; abilityObserver = nil
    }

}
