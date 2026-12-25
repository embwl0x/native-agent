import Darwin
import Synchronization
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `ToolPrimitiveBroker+Programs.swift` | Owned subprocess lifecycle; a program that would not end is read from its process group until it is gone |

extension ToolPrimitiveBroker {
    private static let unended = Mutex<[(part: String, pid: Int32, group: UUID, since: Date)]>([])

    static func stillRunning() -> [(part: String, pid: Int32, words: String, since: Date)] {
        unended.withLock { held in
            held = held.filter { OwnedProcessGroup.owner($0.pid)?.identity == $0.group }
            return held.map { ($0.part, $0.pid, OwnedProcessGroup.owner($0.pid)?.failure ?? "", $0.since) }
        }
    }

    func program(_ operation: String, args: [String: JSONValue], buffered: Bool, host: any OwnedProgramToolHost,
        execution: OwnedProgramExecution) async throws -> JSONValue {
        let onActivity = execution.onActivity
        if operation == "program.start" {
            let command = try text(args, "command")
            let lookupEnvironment: [String: String]?
            if command.contains("/") {
                lookupEnvironment = nil
            } else {
                _ = try await host.performReach("program.access", arguments: .object([:]), execution: execution)
                try Task.checkCancellation()
                guard !closed else { throw CancellationError() }
                lookupEnvironment = try Self.programEnvironment()
            }
            guard let path = AgentHostCommandLines.resolveCommand(command, environment: lookupEnvironment) else {
                throw SenseFailure(code: "program_not_found", message: """
                    \(command) is not an executable path or a program on the login PATH. Set program.start command to the installed executable's absolute \
                    path, or install the required program first.
                    """)
            }
            guard let identity = AgentHostCommandLines.identity(ofExecutable: path) else {
                throw SenseFailure(code: "program_unreadable", message: """
                    Executable \(path) could not be read. Inspect that file's existence and permissions; repair them or select the intended installed \
                    executable in program.start command.
                    """)
            }
            let given = try await inserting(args, ["args", "env"], to: .program(path: path, identity: identity))
            guard case .array(let rows) = given["args"] ?? .array([]), case .object(let env) = given["env"] ?? .object([:]),
                  JSONValue.stringArray(.array(rows)).count == rows.count, JSONValue.object(env).stringFields.count == env.count else {
                throw Self.inputFailure("invalid_program_arguments", field: "args/env", accepted: "args: [string], env: {name: string}")
            }
            var launching: [String: JSONValue] = ["executable": .string(path), "args": .array(rows)]
            launching["cwd"] = args["cwd"]
            let launch = Parts.fields(try await host.performReach("program.launch", arguments: .object(launching), execution: execution))
            guard let executable = launch["executable"]?.stringValue, let cwd = launch["cwd"]?.stringValue else {
                throw SenseFailure(code: "program_launch_plan_missing", message: """
                    program.launch returned no executable or cwd for \(path). Inspect the shell admission failure; repair that launch plan before \
                    starting the program.
                    """)
            }
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            var environment = try (lookupEnvironment ?? Self.programEnvironment()).merging(JSONValue.object(env).stringFields) { $1 }
            if let prefix = launch["path_prefix"]?.stringValue, let path = environment["PATH"] {
                environment["PATH"] = prefix + ":" + path
            }
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            guard AgentHostCommandLines.identity(ofExecutable: path) == identity else {
                throw SenseFailure(code: "program_changed", message: """
                    \(path) changed before launch; this program did not start. Inspect the executable now at that path before deciding whether to start \
                    it.
                    """)
            }
            let process = ManagedProcess(), input = Pipe(), output = Pipe(), errors = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = JSONValue.stringArray(launch["arguments"])
            process.environment = environment
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
            process.standardInput = input; process.standardOutput = output; process.standardError = errors
            let writing = input.fileHandleForWriting.fileDescriptor
            _ = fcntl(writing, F_SETNOSIGPIPE, 1)
            _ = fcntl(writing, F_SETFL, fcntl(writing, F_GETFL) | O_NONBLOCK)
            let arrivals = AsyncStream<Arrival>.makeStream(), backlog = Program.Backlog()
            let bound = Self.byteLimit
            func kept(_ stream: String) -> @Sendable (Data) -> Void {
                { data in
                    let kept = backlog.keep(data.count, bound: bound)
                    if kept.keep { arrivals.continuation.yield(.bytes(data, stream: stream, eof: false)) }
                    else if kept.crossed {
                        arrivals.continuation.yield(.failed(SenseFailure(code: "output_limit",
                            message: "The program wrote more than 4 MiB that was not read yet, so it was ended. "
                            + "Read its output as it comes (program.receive), or have it write less.")))
                    }
                }
            }
            let partID = abilityID, id = UUID().uuidString
            @Sendable func terminated(_ process: ManagedProcess, drains: [ProcessPipeDrain]) {
                for drain in drains { drain.stopAndWait() }
                if let failure = process.terminationError {
                    arrivals.continuation.yield(.failed(SenseFailure(code: "termination_incomplete", message: failure)))
                    let pid = process.processIdentifier
                    if let group = OwnedProcessGroup.owner(pid) {
                        Self.unended.withLock { $0.append((partID, pid, group.identity, Date())) }
                        NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil)
                        group.whenReaped { NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil) }
                    }
                }
                arrivals.continuation.yield(.exit(process.terminationStatus)); arrivals.continuation.finish()
            }
            let readers = [output.fileHandleForReading, errors.fileHandleForReading]
            var drains: [ProcessPipeDrain] = []
            do {
                for (handle, stream) in zip(readers, ["stdout", "stderr"]) {
                    drains.append(try ProcessPipeDrain(handle: handle, onData: kept(stream)))
                }
                process.terminationHandler = { [drains] in terminated($0, drains: drains) }
                try process.run()
            } catch {
                let owned = [input.fileHandleForWriting, input.fileHandleForReading, output.fileHandleForWriting, errors.fileHandleForWriting]
                for handle in owned + readers.dropFirst(drains.count) { try? handle.close() }
                for drain in drains { drain.stop() }
                for drain in drains { await drain.wait() }
                throw error
            }
            let launched = ProcessTreeReaper.snapshot(rootPID: process.processIdentifier)
            programs[id] = Program(process: process, input: input.fileHandleForWriting, path: path, identity: identity, launched: launched, backlog: backlog)
            Task.detached { for await arrival in arrivals.stream { await self.arrive(id, arrival) } }
            return .object(["id": .string(id), "pid": .int(Int64(process.processIdentifier))])
        }
        let id = try text(args, "id")
        guard let program = programs[id] else { throw Self.inputFailure("invalid_handle", field: "id",
            accepted: "a live program.start id from this ability", detail: "This ability does not own that program.") }
        do { _ = try await host.performReach("program.access", arguments: .object([:]), execution: execution) }
        catch { endProgram(id); throw error }
        let watched = operation == "program.receive" && !buffered ? execution.turn?.enclosingCall.flatMap { watch in
            program.process.callLife(what: "the program \(URL(fileURLWithPath: program.path).lastPathComponent)").map { (watch, watch.attach($0)) }
        } : nil
        defer { if case let (watch, id)? = watched { watch.detach(id) } }
        switch operation {
        case "program.send":
            let data = try Self.outgoing(try await inserting(args, ["text"], to: .program(path: program.path, identity: program.identity)))
            return try await write(data, to: program, onActivity: onActivity)
        case "program.receive":
            while true {
                guard let arrival = try await next(id, buffered: buffered, onActivity: onActivity) else { return Self.noOutput }
                switch arrival {
                case .bytes(let data, let stream?, _):
                    program.backlog.read(data.count)
                    if var piece = piece(id + stream, data, end: false) {
                        piece["stream"] = .string(stream); piece["eof"] = .bool(false)
                        return bufferedReply(piece, id: id)
                    }
                case .exit(let status):
                    for stream in ["stdout", "stderr"] {
                        if var piece = piece(id + stream, Data(), end: true) {
                            inbox[id, default: []].insert(.exit(status), at: 0)
                            piece["stream"] = .string(stream); piece["eof"] = .bool(false)
                            return bufferedReply(piece, id: id)
                        }
                    }
                    return bufferedReply(["text": .string(""), "eof": .bool(true), "exit_code": .int(Int64(status))], id: id)
                case .failed(let error): endProgram(id); throw error
                default: throw CancellationError()
                }
            }
        default:
            endProgram(id)
            let process = program.process
            await Task.detached { process.waitForSettlement() }.value
            if let failure = process.terminationError { throw SenseFailure(code: "termination_incomplete", message: failure) }
            return .object(["id": .string(id)])
        }
    }

    private static func programEnvironment() throws(SenseFailure) -> [String: String] {
        switch AgentHostCommandLines.loginEnvironment {
        case .success(let environment): return environment
        case .failure(let error): throw SenseFailure(code: "program_login_environment_unavailable", message: error.message)
        }
    }

    private func write(_ data: Data, to program: Program, onActivity: (@Sendable () -> Void)?) async throws -> JSONValue {
        let pending = Mutex<Data?>(data)
        return try await withTaskCancellationHandler {
            guard !program.ended, program.sending == nil else {
                let refusal = program.ended ? Program.gone : Program.busy
                return ToolHost.failure(contextualFailure(refusal, operation: "program.send"), effects: "none", execution: "not_run")
            }
            try Task.checkCancellation()
            let input = program.input
            let (stream, done) = AsyncThrowingStream<Void, Error>.makeStream()
            program.sending = { error in
                pending.withLock { $0 = nil }
                input.writeabilityHandler = nil
                done.finish(throwing: error)
            }
            defer { program.sending?(CancellationError()); program.sending = nil }
            input.writeabilityHandler = { handle in
                pending.withLock { rest in
                    guard let bytes = rest else { return }
                    let wrote = unsafe bytes.withUnsafeBytes { unsafe Darwin.write(handle.fileDescriptor, $0.baseAddress, $0.count) }, failure = errno
                    if wrote < 0, failure != EAGAIN, failure != EINTR {
                        rest = nil
                        if failure == EPIPE { return done.finish(throwing: Program.gone) }
                        return done.finish(throwing: POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO))
                    }
                    rest = bytes.dropFirst(max(wrote, 0))
                    if rest?.isEmpty == true { rest = nil; done.yield(()); done.finish() }
                }
            }
            var iterator = stream.makeAsyncIterator()
            do { guard try await iterator.next() != nil else { throw CancellationError() } }
            catch let refusal as SenseFailure where refusal == Program.gone {
                program.closeInput()
                return ToolHost.failure(contextualFailure(refusal, operation: "program.send"), effects: "unknown", execution: "attempted")
            }
            onActivity?()
            return .object(["bytes": .int(Int64(data.count))])
        } onCancel: { pending.withLock { $0 = nil } }
    }

    func endProgram(_ id: String) {
        programs.removeValue(forKey: id)?.end()
        forget(id)
    }
}
