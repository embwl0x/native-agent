import Foundation
import Darwin
import Synchronization
@unsafe @preconcurrency import Dispatch
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `CodexProcessInvocation.swift` | Codex process, strict UTF-8 pipes, stdout settlement and exit receipt |

final class CodexUTF8Output: Sendable {
    struct Snapshot: Sendable {
        let text: String
        let undecodable: Data
    }
    private let state = Mutex((pending: [UInt8](), text: "", invalid: false))

    func append(_ data: Data) -> String? {
        state.withLock { state in
            state.pending.append(contentsOf: data)
            guard !state.invalid else { return nil }
            var cursor = 0
            while cursor < state.pending.count {
                let first = state.pending[cursor]
                let width: Int
                switch first {
                case 0...0x7F: width = 1
                case 0xC2...0xDF: width = 2
                case 0xE0...0xEF: width = 3
                case 0xF0...0xF4: width = 4
                default: state.invalid = true; width = 0
                }
                guard !state.invalid else { break }
                for offset in 1..<width {
                    guard cursor + offset < state.pending.count else { break }
                    let byte = state.pending[cursor + offset]
                    let range: ClosedRange<UInt8>
                    if offset == 1, first == 0xE0 { range = 0xA0...0xBF }
                    else if offset == 1, first == 0xED { range = 0x80...0x9F }
                    else if offset == 1, first == 0xF0 { range = 0x90...0xBF }
                    else if offset == 1, first == 0xF4 { range = 0x80...0x8F }
                    else { range = 0x80...0xBF }
                    if !range.contains(byte) { state.invalid = true; break }
                }
                guard !state.invalid, cursor + width <= state.pending.count else { break }
                cursor += width
            }
            guard cursor > 0 else { return nil }
            let delta = String(decoding: state.pending.prefix(cursor), as: UTF8.self)
            state.pending.removeFirst(cursor)
            state.text += delta
            return delta
        }
    }

    func finish() -> Snapshot {
        state.withLock { state in Snapshot(text: state.text, undecodable: Data(state.pending)) }
    }
}

struct CodexOutputEncodingFailure: Error, Sendable, LocalizedError, ProviderFailureWrapping {
    let stdout: CodexUTF8Output.Snapshot
    let stderr: CodexUTF8Output.Snapshot
    var providerFailureCause: Error { ProviderFailure.Diagnostic(cause: .malformedResponse, detail: detail) }
    var providerWorkState: ProviderFailure.WorkState? { .outcomeUnknown }
    var errorDescription: String? { detail }
    private var detail: String {
        """
            Codex output was not valid UTF-8: stdout retained \(stdout.text.utf8.count) valid bytes and \(stdout.undecodable.count) undecodable bytes; \
            stderr retained \(stderr.text.utf8.count) valid bytes and \(stderr.undecodable.count) undecodable bytes. The reply is incomplete; inspect the \
            Codex output encoding before another call.
            """
    }
}

private final class CodexProcessInput: Sendable {
    private struct State {
        var channel: DispatchIO?
        var cancelled = false
        var failure: String?
    }
    private let state = Mutex(State())
    private let finished = DispatchGroup()

    init(handle: FileHandle, data: Data, onFailure: @escaping @Sendable () -> Void) throws {
        let descriptor = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard fcntl(descriptor, F_SETNOSIGPIPE, 1) == 0 else {
            let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            Darwin.close(descriptor)
            throw error
        }
        do { try handle.close() }
        catch { Darwin.close(descriptor); throw error }
        let queue = DispatchQueue(label: "NativeAgent.codex.stdin")
        finished.enter()
        let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: queue) { [self] error in
            let closed = Darwin.close(descriptor)
            let closeError = errno
            state.withLock {
                if error != 0, !$0.cancelled {
                    $0.failure = "Codex stdin cleanup failed: \(NSError(domain: NSPOSIXErrorDomain, code: Int(error)).localizedDescription)"
                }
                if closed != 0 {
                    $0.failure = "Codex stdin close failed: \(NSError(domain: NSPOSIXErrorDomain, code: Int(closeError)).localizedDescription)"
                }
                $0.channel = nil
            }
            finished.leave()
        }
        state.withLock { $0.channel = channel }
        let bytes = unsafe data.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
        channel.write(offset: 0, data: bytes, queue: queue) { [self] done, _, error in
            if error != 0 {
                let failed = state.withLock {
                    guard !$0.cancelled else { return false }
                    $0.failure = "Could not deliver Codex stdin: \(NSError(domain: NSPOSIXErrorDomain, code: Int(error)).localizedDescription)"
                    return true
                }
                if failed { onFailure() }
            }
            if done { channel.close() }
        }
    }

    var captureFailure: String? { state.withLock { $0.failure } }
    func wait() { finished.wait() }
    func stop() {
        let channel = state.withLock { $0.cancelled = true; return $0.channel }
        channel?.close(flags: .stop)
    }
}

struct CodexProcessInvocation: Sendable {
    let executable: String
    let arguments: [String]
    let stdin: String
    let environment: [String: String]
    let call: LLMCall
    let images: [(fileExtension: String, data: Data)]
    let measuresUsage: Bool

    private func run(
        stdout: @escaping @Sendable (Data) -> Void,
        stdoutClosed: @escaping @Sendable (ProcessPipeDrain.End) -> Void,
        stderr: @escaping @Sendable (Data) -> Void,
        exited: @escaping @Sendable (Int32, String?) -> Void
    ) throws {
        let proc = ManagedProcess()
        proc.life = call.turn?.enclosingCall
        var environment = self.environment
        environment["PATH"] = CodexExecutable.augmentedPath(environment["PATH"])
        proc.executableURL = try CodexExecutable.resolveCodexExecutable(
            environment: environment, program: executable)
        let imageDirectory: URL?
        if images.isEmpty {
            imageDirectory = nil
        } else {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("nativeagent-codex-images-\(UUID().uuidString)", isDirectory: true)
            guard !directory.path.contains(",") else {
                throw LLMError.providerError(message: "Codex CLI cannot attach images from a temporary path containing a comma.")
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            imageDirectory = directory
        }
        var launched = false
        defer {
            if !launched, let failure = Self.removeImageDirectory(imageDirectory) {
                TurnTraceBus.fireFromContext(kind: "codex.attachment.cleanupFailed", surface: call.surface,
                    payload: .object(["cause": .string(failure)]), turn: call.turn)
            }
        }
        var childArguments = arguments
        if let imageDirectory {
            for (index, image) in images.enumerated() {
                let file = imageDirectory.appendingPathComponent("image-\(index + 1).\(image.fileExtension)")
                try image.data.write(to: file, options: .withoutOverwriting)
                childArguments += ["--image", file.path]
            }
            childArguments += ["--ephemeral", "--", "-"]
            try Task.checkCancellation()
        }
        proc.arguments = childArguments
        proc.environment = environment
        let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = inPipe
        let stdoutReader: ProcessPipeDrain
        let stderrReader: ProcessPipeDrain
        do {
            stdoutReader = try ProcessPipeDrain(handle: outPipe.fileHandleForReading, onData: stdout, onEnd: stdoutClosed)
            do {
                stderrReader = try ProcessPipeDrain(handle: errPipe.fileHandleForReading, onData: stderr)
            } catch {
                stdoutReader.stopAndWait()
                throw error
            }
        } catch {
            for pipe in [outPipe, errPipe, inPipe] {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
            throw error
        }
        let input: CodexProcessInput
        do {
            input = try CodexProcessInput(handle: inPipe.fileHandleForWriting, data: Data(stdin.utf8)) {
                if proc.isRunning { ProcessTreeReaper.quiesceAndKill(proc.groupSnapshot) }
            }
        } catch {
            stdoutReader.stopAndWait()
            stderrReader.stopAndWait()
            throw error
        }
        let processEnd = AsyncStream<Void>.makeStream()
        proc.terminationHandler = { p in
            defer { processEnd.continuation.finish() }
            if p.terminationError != nil {
                input.stop()
                stdoutReader.stop()
                stderrReader.stop()
            }
            input.wait()
            stdoutReader.waitForEOF()
            stderrReader.waitForEOF()
            let failures = [p.terminationError, input.captureFailure, stdoutReader.captureFailure,
                            stderrReader.captureFailure, Self.removeImageDirectory(imageDirectory)].compactMap { $0 }
            let failure = failures.isEmpty ? nil : failures.joined(separator: "; ")
            exited(p.terminationStatus, failure)
        }
        do {
            try proc.run()
            launched = true
            if measuresUsage { call.lifetime.sending?() }
            call.lifetime.transportDispatched?()
        } catch {
            input.stop()
            input.wait()
            stdoutReader.stopAndWait()
            stderrReader.stopAndWait()
            for pipe in [outPipe, errPipe, inPipe] {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
            throw error
        }
        if measuresUsage, let work = call.replyWork {
            let drain = Task {
                var iterator = processEnd.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            let group = proc.groupSnapshot
            work.own(drain, stop: { ProcessTreeReaper.quiesceAndKill(group) })
        }
        if input.captureFailure != nil, proc.isRunning { ProcessTreeReaper.quiesceAndKill(proc.groupSnapshot) }
    }

    private static func removeImageDirectory(_ directory: URL?) -> String? {
        guard let directory else { return nil }
        do {
            try FileManager.default.removeItem(at: directory)
            return nil
        } catch {
            return "Codex image attachment cleanup failed: \(error.localizedDescription)"
        }
    }

    func stream() -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { [inv = self] continuation in
            let activity = inv.call.lifetime.activity
            let admitted = inv.call.lifetime.admitted
            let stdout = CodexUTF8Output(), stderr = CodexUTF8Output()
            do {
                try inv.run(stdout: { data in
                    if !data.isEmpty { activity?(); admitted?() }
                    if let text = stdout.append(data) { continuation.yield(text) }
                }, stdoutClosed: { ending in
                    let out = stdout.finish()
                    switch ending {
                    case .stopped: break
                    case .failed(let detail):
                        continuation.finish(throwing: LLMError.underlying(message: "Codex stdout capture failed: \(detail)"))
                    case .eof:
                        if !out.undecodable.isEmpty {
                            continuation.finish(throwing: CodexOutputEncodingFailure(stdout: out, stderr: stderr.finish()))
                        } else if !inv.measuresUsage, out.text.contains(where: { !$0.isWhitespace }) {
                            continuation.finish()
                        }
                    }
                }, stderr: { data in
                    if !data.isEmpty { activity?() }
                    _ = stderr.append(data)
                }, exited: { status, failure in
                    let out = stdout.finish(), err = stderr.finish()
                    let cause: Error?
                    if let failure {
                        cause = LLMError.underlying(message: "Codex process capture failed: \(failure)")
                    } else if !out.undecodable.isEmpty || !err.undecodable.isEmpty {
                        cause = CodexOutputEncodingFailure(stdout: out, stderr: err)
                    } else if status != 0 {
                        cause = CodexProcess.classifyCodexFailure(exitCode: status, stdout: out.text, stderr: err.text)
                    } else { cause = nil }
                    var payload: [String: JSONValue] = ["exitCode": .int(Int64(status)), "status": .string(cause == nil ? "completed" : "failed")]
                    if let cause { payload["cause"] = .string(ProviderFailure.diagnosticDescription(cause)) }
                    TurnTraceBus.fireFromContext(kind: "codex.process.exited", surface: inv.call.surface,
                        payload: .object(payload), turn: inv.call.turn)
                    if let cause { continuation.finish(throwing: cause) }
                    else { continuation.finish() }
                })
            } catch {
                continuation.finish(throwing: LLMError.underlying(message: "codex: \(error)"))
            }
        }
    }
}
