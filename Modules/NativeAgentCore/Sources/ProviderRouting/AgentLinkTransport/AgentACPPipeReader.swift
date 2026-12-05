import Darwin
import Dispatch
import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `AgentACPPipeReader.swift` | Bounded ACP pipe reads, backpressure and closure |

/// Per-process kernel readiness avoids an idle pipe starving other connections on Foundation's shared reader. One consumer preserves wire order and
/// backpressure without blocking reads or per-chunk tasks.
final class AgentACPPipeReader: Sendable {
    let closed = ScopedWaiter()
    let chunks: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private let source: any DispatchSourceRead
    private let fd: Int32
    private let state = Mutex((bufferedChunks: 0, suspended: false))

    init(handle: FileHandle) throws {
        let owned = dup(handle.fileDescriptor)
        guard owned >= 0 else { throw AgentACPClient.Failure.unavailable }
        let flags = fcntl(owned, F_GETFL)
        guard flags >= 0, fcntl(owned, F_SETFL, flags | O_NONBLOCK) == 0,
              fcntl(owned, F_SETFD, FD_CLOEXEC) == 0 else {
            Darwin.close(owned)
            throw AgentACPClient.Failure.unavailable
        }
        fd = owned
        let pair = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))
        chunks = pair.stream; continuation = pair.continuation
        source = DispatchSource.makeReadSource(fileDescriptor: owned,
            queue: DispatchQueue(label: "nativeagent.acp.pipe.\(owned)", qos: .userInitiated))
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { [closed] in Darwin.close(owned); closed.resume() }
        continuation.onTermination = { [weak self] _ in self?.cancel() }
        source.resume()
    }

    func consumed() {
        state.withLock {
            $0.bufferedChunks -= 1
            if $0.suspended { $0.suspended = false; source.resume() }
        }
    }

    func cancel(throwing error: (any Error)? = nil) {
        state.withLock {
            if $0.suspended { $0.suspended = false; source.resume() }
            source.cancel()
        }
        continuation.finish(throwing: error)
    }

    deinit { cancel() }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let readable = state.withLock { state in
                guard !source.isCancelled else { return false }
                if state.bufferedChunks == 16 {
                    state.suspended = true; source.suspend()
                    return false
                }
                return true
            }
            guard readable else { return }
            let count = buffer.withUnsafeMutableBytes { unsafe Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                state.withLock { $0.bufferedChunks += 1 }
                switch continuation.yield(Data(buffer.prefix(count))) {
                case .enqueued: continue
                case .dropped:
                    continuation.finish(throwing: AgentACPClient.Failure.interrupted)
                    cancel(); return
                case .terminated: cancel(); return
                @unknown default:
                    continuation.finish(throwing: AgentACPClient.Failure.interrupted)
                    cancel(); return
                }
            }
            if count == 0 { cancel(); return }
            if errno == EINTR { continue }
            if errno == EAGAIN || errno == EWOULDBLOCK { return }
            continuation.finish(throwing: AgentACPClient.Failure.interrupted)
            cancel(); return
        }
    }
}
