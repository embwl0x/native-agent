import Dispatch
import Foundation
import Synchronization
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import Darwin
import AppKit
import Carbon
import OSAKit
import os
// Blueprint: | `ProcessExecution.swift` | Process group launch and cancellation, TERM grace, input delivery and pipe settlement |

public struct ProcessRunResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public init(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        timedOut: Bool = false,
        stdoutTruncated: Bool = false,
        stderrTruncated: Bool = false
    ) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
    }
}

public struct ProcessRunCancellation: Error, Sendable, LocalizedError {
    public let result: ProcessRunResult
    public let channels: [String]
    public init(result: ProcessRunResult, channels: [String] = []) {
        self.result = result
        self.channels = channels
    }
    public var errorDescription: String? { "Process cancelled after launch; captured output is retained in result." }
}

public struct ProcessRunIOFailure: Error, Sendable, LocalizedError {
    public let result: ProcessRunResult
    public let channels: [String]
    public var errorDescription: String? {
        """
            Subprocess exchange incomplete (\(channels.joined(separator: "; "))). Effects may have occurred; inspect the receiving system before repeating the \
            command.
            """
    }
}

public final class ProcessExecution: Sendable {
    public static let defaultOutputByteLimit = 1_048_576

    public init() {}

    private final class _InputDelivery: @unchecked Sendable {
        private let queue = DispatchQueue(label: "NativeAgent.process.stdin")
        private let handle: FileHandle
        private let data: Data
        private let source: DispatchSourceWrite
        private let completion = DispatchGroup()
        private var offset = 0
        private var failure: String?

        init(handle: FileHandle, data: Data) throws {
            self.handle = handle
            self.data = data
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw MacControlError.ioFailure("process_stdin_setup_failed: \(errno)")
            }
            guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
                throw MacControlError.ioFailure("process_stdin_setup_failed: \(errno)")
            }
            source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
            completion.enter()
            source.setEventHandler { [self] in writeAvailable() }
            source.setCancelHandler { [self] in
                do { try handle.close() }
                catch { failure = failure ?? "stdin close: \(error.localizedDescription)" }
                completion.leave()
                source.setEventHandler(handler: nil)
                source.setCancelHandler(handler: nil)
            }
            source.resume()
        }

        private func writeAvailable() {
            guard !source.isCancelled else { return }
            for _ in 0..<64 {
                if offset == data.count { source.cancel(); return }
                let count = unsafe data.withUnsafeBytes { bytes in
                    unsafe Darwin.write(handle.fileDescriptor, bytes.baseAddress!.advanced(by: offset), min(65_536, data.count - offset))
                }
                if count > 0 { offset += count }
                else if count < 0, errno == EINTR { continue }
                else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { return }
                else {
                    failure = "stdin write: errno \(errno), delivered \(offset) of \(data.count) bytes"
                    source.cancel()
                    return
                }
            }
        }

        func stop() {
            queue.async { [self] in
                guard !source.isCancelled else { return }
                if offset != data.count {
                    failure = "stdin incomplete: delivered \(offset) of \(data.count) bytes before process settlement"
                }
                source.cancel()
            }
        }

        func wait() async -> String? {
            await withCheckedContinuation { done in
                completion.notify(queue: queue) { [self] in done.resume(returning: failure) }
            }
        }
    }

    struct Output: Sendable {
        struct Bytes: Sendable {
            var data = Data()
            var truncated = false
        }
        private final class Buffer: Sendable {
            let bytes = Mutex(Bytes())
        }

        let drain: ProcessPipeDrain
        private let buffer: Buffer
        var bytes: Bytes { buffer.bytes.withLock { $0 } }

        init(_ pipe: Pipe, limit: Int?, life: TurnDeadline? = nil) throws {
            let buffer = Buffer()
            self.buffer = buffer
            let capacity = max(0, limit ?? Int.max)
            drain = try ProcessPipeDrain(handle: pipe.fileHandleForReading) { chunk in
                buffer.bytes.withLock { bytes in
                    let retained = min(chunk.count, max(0, capacity - bytes.data.count))
                    bytes.data.append(chunk.prefix(retained))
                    if retained < chunk.count { bytes.truncated = true }
                }
                life?.moved()
            }
        }
    }

    final class Launch: Sendable {
        private enum Phase { case ready, running, expired, stopped, settled }
        private struct State {
            var phase = Phase.ready
            var timedOut = false
        }
        private let state = Mutex(State())
        private let wake = DispatchSemaphore(value: 0)
        private let process: ManagedProcess

        init(_ process: ManagedProcess) { self.process = process }

        func start(timeout: TimeInterval? = nil) throws {
            try state.withLock { state in
                try Task.checkCancellation()
                guard state.phase == .ready else { throw CancellationError() }
                try process.run(timeout: timeout)
                state.phase = .running
            }
        }

        func cancel() {
            let kill = state.withLock { state in
                guard state.phase != .settled, state.phase != .stopped else { return false }
                defer { state.phase = .stopped }
                return state.phase != .ready
            }
            wake.signal()
            if kill { ProcessTreeReaper.quiesceAndKill(process.groupSnapshot) }
        }

        func settled() {
            state.withLock { $0.phase = .settled }
            wake.signal()
        }

        func watch(until deadline: DispatchTime) {
            let thread = Thread { [self] in
                guard wake.wait(timeout: deadline) == .timedOut else { return }
                let expired = state.withLock { state in
                    guard state.phase == .running, process.isRunning, process.terminationError == nil else { return false }
                    state.phase = .expired
                    state.timedOut = true
                    return true
                }
                guard expired else { return }
                let snapshot = process.groupSnapshot
                ProcessTreeReaper.signal(snapshot, signal: SIGTERM)
                if wake.wait(timeout: .now() + .seconds(2)) == .timedOut,
                   state.withLock({ $0.phase == .expired }), process.isRunning, process.terminationError == nil {
                    ProcessTreeReaper.quiesceAndKill(snapshot)
                }
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }

        var didTimeOut: Bool { state.withLock { $0.timedOut } }
    }

    public func run(executable: String, arguments: [String], timeoutSeconds: Int) async throws -> ProcessRunResult {
        try await run(
            executable: executable,
            arguments: arguments,
            currentDirectory: nil,
            environment: nil,
            standardInput: nil,
            timeoutSeconds: TimeInterval(timeoutSeconds),
            outputByteLimit: nil
        )
    }

    @concurrent public func run(
        executable: String,
        arguments: [String],
        currentDirectory: URL?,
        environment: [String: String]?,
        standardInput: Data?,
        timeoutSeconds: TimeInterval?,
        outputByteLimit: Int? = nil,
        life: TurnDeadline? = nil,
        launchFailure: @Sendable (Error) -> Error = { MacControlError.ioFailure("Process.run() failed: \($0)") }
    ) async throws -> ProcessRunResult {
        try Task.checkCancellation()
        let timeoutDeadline: DispatchTime?
        if let timeoutSeconds {
            let epoch = DispatchTime.now().uptimeNanoseconds
            guard timeoutSeconds.isFinite, timeoutSeconds > 0,
                  let milliseconds = Int(exactly: (timeoutSeconds * 1_000).rounded(.up)),
                  milliseconds > 0,
                  epoch <= UInt64(Int64.max),
                  UInt64(milliseconds) <= (UInt64(Int64.max) - epoch) / 1_000_000 else {
                throw MacControlError.ioFailure("invalid_process_timeout: deadline must be finite, positive and representable")
            }
            timeoutDeadline = DispatchTime(uptimeNanoseconds: epoch + UInt64(milliseconds) * 1_000_000)
        } else { timeoutDeadline = nil }
        let proc = ManagedProcess()
        proc.life = life
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = currentDirectory
        proc.environment = environment
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let inputPipe = standardInput.map { _ in Pipe() }
        proc.standardInput = inputPipe ?? FileHandle.nullDevice
        let inputDelivery: _InputDelivery?
        if let inputPipe, let standardInput {
            inputDelivery = try _InputDelivery(handle: inputPipe.fileHandleForWriting, data: standardInput)
        } else { inputDelivery = nil }

        let limit = outputByteLimit ?? Self.defaultOutputByteLimit
        let out: Output, err: Output
        do {
            out = try Output(outPipe, limit: limit, life: life)
            do { err = try Output(errPipe, limit: limit, life: life) }
            catch { out.drain.stop(); throw error }
        } catch {
            inputDelivery?.stop()
            throw MacControlError.ioFailure(error.localizedDescription)
        }

        let completion = ContinuationOnce<Void>()
        let launch = Launch(proc)
        let finish: @Sendable () -> Void = {
            launch.settled()
            inputDelivery?.stop()
            out.drain.stop()
            err.drain.stop()
            completion.resume(())
        }
        proc.terminationHandler = { _ in finish() }
        defer { proc.terminationHandler = nil }
        try await withTaskCancellationHandler {
            do { try launch.start() }
            catch {
                finish()
                if error is CancellationError { throw error }
                throw launchFailure(error)
            }
            if let timeoutDeadline { launch.watch(until: timeoutDeadline) }
            await completion.wait()
            await out.drain.wait()
            await err.drain.wait()
        } onCancel: { launch.cancel() }
        let inputFailure = await inputDelivery?.wait()
        let stdout = out.bytes, stderr = err.bytes
        let result = ProcessRunResult(
            exitCode: proc.terminationStatus,
            stdout: String(decoding: stdout.data, as: UTF8.self),
            stderr: String(decoding: stderr.data, as: UTF8.self),
            timedOut: launch.didTimeOut,
            stdoutTruncated: stdout.truncated,
            stderrTruncated: stderr.truncated
        )
        var channelFailures: [String] = []
        if let terminationError = proc.terminationError { channelFailures.append(terminationError) }
        if let inputFailure { channelFailures.append(inputFailure) }
        if out.drain.captureIncomplete { channelFailures.append("stdout capture incomplete") }
        if err.drain.captureIncomplete { channelFailures.append("stderr capture incomplete") }
        if Task.isCancelled { throw ProcessRunCancellation(result: result, channels: channelFailures) }
        if !channelFailures.isEmpty {
            throw ProcessRunIOFailure(result: result, channels: channelFailures)
        }
        return result
    }
}
