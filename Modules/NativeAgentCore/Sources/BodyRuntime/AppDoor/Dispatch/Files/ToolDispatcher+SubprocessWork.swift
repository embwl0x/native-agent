import Foundation
import Synchronization
import NativeAgentCore
import Dispatch
import SenseCore
// Blueprint: | `ToolDispatcher+SubprocessWork.swift` | `SubprocessWork`, `settle`; one process owner; output/audit settlement |

extension ToolDispatcher {
    final class InvokeOutputCapture: Sendable {
        private let stdoutBuffer: BoundedBuffer
        private let stderrBuffer: BoundedBuffer
        private let stdoutDrain: ProcessPipeDrain
        private let stderrDrain: ProcessPipeDrain
        private let stdout: Pipe
        private let stderr: Pipe
        private let process: ManagedProcess

        init(process: ManagedProcess, stdoutCap: Int = 512 * 1024, stderrCap: Int = 128 * 1024,
             onStdoutLine: (@Sendable (String) -> Void)? = nil) throws {
            let stdout = Pipe(), stderr = Pipe()
            self.stdout = stdout
            self.stderr = stderr
            self.process = process
            let stdoutBuffer = BoundedBuffer(cap: stdoutCap, onLine: onStdoutLine)
            let stderrBuffer = BoundedBuffer(cap: stderrCap)
            self.stdoutBuffer = stdoutBuffer
            self.stderrBuffer = stderrBuffer
            process.standardOutput = stdout
            process.standardError = stderr
            let stdoutDrain = try ProcessPipeDrain(handle: stdout.fileHandleForReading) { stdoutBuffer.append($0); process.life?.moved() }
            do {
                stderrDrain = try ProcessPipeDrain(handle: stderr.fileHandleForReading) { stderrBuffer.append($0); process.life?.moved() }
            } catch {
                stdoutDrain.stopAndWait()
                throw error
            }
            self.stdoutDrain = stdoutDrain
        }

        private func stopReading() {
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            stdoutDrain.stopAndWait()
            stderrDrain.stopAndWait()
            stdoutBuffer.finishLines()
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
        }

        var truncated: Bool { stdoutBuffer.truncated || stderrBuffer.truncated }
        var hasOutput: Bool { stdoutBuffer.hasOutput || stderrBuffer.hasOutput }

        static func safe(_ text: String) -> String { ToolDispatcher.builderAuditText(TurnTraceRedactor.redactText(text)) }

        var ended: (stdout: String, stderr: String) {
            func kept(_ buffer: BoundedBuffer) -> String {
                ToolDispatcher.headTailPreserve(Self.safe(buffer.text), headBudget: 65_536, tailBudget: 196_608).0
            }
            return (kept(stdoutBuffer), kept(stderrBuffer))
        }

        var soFar: (stdout: String, stderr: String?, truncated: Bool) {
            let out = Self.safe(stdoutBuffer.text), err = Self.safe(stderrBuffer.text)
            let room = 4_096
            return (String(out.suffix(room)), err.isEmpty ? nil : String(err.suffix(room)),
                    truncated || out.count > room || err.count > room)
        }

        func finish(appendTruncationNotes: Bool = true) -> (stdout: String, stderr: String, checkedStdout: String?) {
            stopReading()
            let stdoutData = stdoutBuffer.data
            let stderrData = stderrBuffer.data
            let checkedStdout = String(data: stdoutData, encoding: .utf8)
            var stdoutText = checkedStdout ?? decodeUndecodable(stdoutData, stream: "stdout")
            var stderrText = String(data: stderrData, encoding: .utf8) ?? decodeUndecodable(stderrData, stream: "stderr")
            if let failure = process.terminationError { stderrText += "\n" + failure }
            if appendTruncationNotes, stdoutBuffer.truncated {
                stdoutText += "\n[stdout truncated]"
            }
            if appendTruncationNotes, stderrBuffer.truncated {
                stderrText += "\n[stderr truncated]"
            }
            return (stdoutText, stderrText, checkedStdout)
        }

        private func decodeUndecodable(_ data: Data, stream: String) -> String {
            String(decoding: data, as: UTF8.self) + "\n[\(stream) contained undecodable UTF-8 bytes; replaced with �]"
        }
    }

    final class SubprocessWork: Sendable {
        struct Exit: Sendable {
            let code: Int32
            let signal: Int32?
            let stopped: Bool
            let timedOut: Bool
            let launchError: String?
            let terminationError: String?
            let launched: Bool
        }
        private let process: ManagedProcess
        private struct State {
            var tree: ProcessTreeSnapshot?
            var deadline: DispatchSourceTimer?
            var stopped = false
            var timedOut = false
            var exited = false
        }
        private let state = Mutex(State())

        init(_ process: ManagedProcess) { self.process = process }

        var live: Bool {
            state.withLock { $0.tree != nil && !$0.exited } && process.isRunning
        }

        var processes: [String]? {
            guard let launch = state.withLock({ $0.tree }), let root = launch.rootIdentity, live else { return nil }
            let now = ProcessTreeReaper.snapshot(rootPID: root.pid, retaining: launch)
            guard now.rootIdentity == root, now.inspectionFailure == nil else { return nil }
            let names = ([root] + now.descendants).compactMap { ProcessTreeReaper.name(of: $0) }
            return names.isEmpty ? nil : Set(names.map(TurnTraceRedactor.redactText)).sorted()
        }

        func stop(timedOut: Bool = false) {
            state.withLock { state in
                if state.exited || state.stopped { return }
                state.stopped = true
                state.timedOut = timedOut
                state.deadline?.cancel()
                if let tree = state.tree {
                    state.tree = ProcessTreeReaper.quiesceAndKill(
                        ProcessTreeReaper.snapshot(rootPID: tree.rootPID, retaining: tree))
                }
            }
        }

        func run<T: Sendable>(
            timeoutSeconds: Int? = nil, reapDescendantsOnExit: Bool = true,
            settlement: @escaping @Sendable (Exit) async -> T
        ) async -> T {
            await withTaskCancellationHandler {
                let error: String? = await withCheckedContinuation { continuation in
                    state.withLock { state in
                        if state.stopped {
                            state.exited = true
                            continuation.resume(returning: nil)
                            return
                        }
                        process.terminationHandler = { [self] _ in
                            self.state.withLock { state in
                                state.exited = true
                                state.deadline?.cancel()
                                state.deadline = nil
                            }
                            continuation.resume(returning: nil)
                        }
                        do {
                            process.reapDescendantsOnExit = reapDescendantsOnExit
                            try process.run()
                            state.tree = ProcessTreeReaper.snapshot(rootPID: process.processIdentifier)
                            if let timeoutSeconds {
                                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                                timer.schedule(deadline: .now() + .seconds(timeoutSeconds))
                                timer.setEventHandler { [self] in stop(timedOut: true) }
                                state.deadline = timer
                                timer.resume()
                            }
                        } catch {
                            state.exited = true
                            continuation.resume(returning: String(describing: error))
                        }
                    }
                }
                return await settle { [self] in
                    process.terminationHandler = nil
                    let signal: Int32? = if case .signaled(let value)? = process.termination { value } else { nil }
                    let exit = state.withLock { state in
                        Exit(code: state.tree == nil ? 127 : process.terminationStatus, signal: signal,
                             stopped: state.stopped && process.terminationError == nil,
                             timedOut: state.timedOut, launchError: error,
                             terminationError: process.terminationError, launched: state.tree != nil)
                    }
                    return await settlement(exit)
                }
            } onCancel: { self.stop() }
        }
    }

    final class BoundedBuffer: Sendable {
        private struct State {
            var head = Data()
            var tail = Data()
            var tailStart = 0
            var truncated = false
            var pendingLine = Data()
            var discardingLine = false
        }
        private let state = Mutex(State())
        private let cap: Int
        private let onLine: (@Sendable (String) -> Void)?
        init(cap: Int, onLine: (@Sendable (String) -> Void)? = nil) { self.cap = cap; self.onLine = onLine }
        func append(_ chunk: Data) {
            for line in store(chunk) { onLine?(line) }
        }
        func finishLines() {
            let rest = state.withLock { state in
                defer { state.pendingLine = Data() }
                return state.pendingLine
            }
            if !rest.isEmpty { onLine?(String(decoding: rest, as: UTF8.self)) }
        }
        private func store(_ chunk: Data) -> [String] {
            state.withLock { state in
                var lines: [String] = []
                if onLine != nil {
                    var start = chunk.startIndex
                    while start < chunk.endIndex {
                        let end = chunk[start...].firstIndex(of: 0x0A) ?? chunk.endIndex
                        if !state.discardingLine, end - start <= cap - state.pendingLine.count {
                            state.pendingLine.append(chunk[start..<end])
                            if end < chunk.endIndex { lines.append(String(decoding: state.pendingLine, as: UTF8.self)) }
                        } else {
                            state.discardingLine = true
                            state.pendingLine.removeAll()
                        }
                        guard end < chunk.endIndex else { break }
                        state.pendingLine.removeAll(keepingCapacity: true)
                        state.discardingLine = false
                        start = end + 1
                    }
                }
                let headCount = min(chunk.count, max(0, cap / 2 - state.head.count))
                state.head.append(chunk.prefix(headCount))
                let rest = chunk.dropFirst(headCount)
                let tailBudget = cap - cap / 2
                guard !rest.isEmpty else { return lines }
                state.truncated = state.truncated || rest.count > tailBudget - state.tail.count
                guard tailBudget > 0 else { return lines }
                if rest.count >= tailBudget {
                    state.tail = Data(rest.suffix(tailBudget))
                    state.tailStart = 0
                } else {
                    let fill = min(rest.count, tailBudget - state.tail.count)
                    state.tail.append(rest.prefix(fill))
                    let overflow = rest.dropFirst(fill)
                    if !overflow.isEmpty {
                        let first = min(overflow.count, tailBudget - state.tailStart)
                        state.tail.replaceSubrange(state.tailStart..<(state.tailStart + first), with: overflow.prefix(first))
                        if first < overflow.count {
                            state.tail.replaceSubrange(0..<(overflow.count - first), with: overflow.dropFirst(first))
                        }
                        state.tailStart = (state.tailStart + overflow.count) % tailBudget
                    }
                }
                return lines
            }
        }
        var hasOutput: Bool { state.withLock { !$0.head.isEmpty || !$0.tail.isEmpty } }
        var data: Data {
            state.withLock { state in
                var output = state.head
                if state.truncated { output.append(Data("\n[output truncated; head and tail retained]\n".utf8)) }
                output.append(state.tail.suffix(from: state.tailStart))
                output.append(state.tail.prefix(state.tailStart))
                return output
            }
        }
        var truncated: Bool {
            state.withLock { $0.truncated }
        }
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    static func headTailPreserve(
        _ text: String,
        headBudget: Int,
        tailBudget: Int
    ) -> (String, Bool) {
        let total = headBudget + tailBudget
        let bytes = text.utf8
        guard bytes.count > total else { return (text, false) }
        var headEnd = bytes.index(bytes.startIndex, offsetBy: headBudget)
        var tailStart = bytes.index(bytes.endIndex, offsetBy: -tailBudget)
        while bytes[headEnd] & 0xC0 == 0x80 { bytes.formIndex(before: &headEnd) }
        while tailStart < bytes.endIndex, bytes[tailStart] & 0xC0 == 0x80 { bytes.formIndex(after: &tailStart) }
        let head = String(decoding: bytes[..<headEnd], as: UTF8.self)
        let tail = String(decoding: bytes[tailStart...], as: UTF8.self)
        let elided = bytes.distance(from: headEnd, to: tailStart)
        let marker = "\n… [\(elided) bytes elided from middle — head+tail kept so trailing build errors survive] …\n"
        return (head + marker + tail, true)
    }

}
