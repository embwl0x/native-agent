import Darwin
import Dispatch
import Foundation
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `AgentACPPipeWriter.swift` | Bounded ACP pipe writes and per-frame completion receipts |

package struct AgentPipePartialWrite: LocalizedError {
    package let cause: any Error
    package var errorDescription: String? { cause.localizedDescription }
}

final class AgentACPPipeWriter: Sendable {
    typealias Receipt = ContinuationOnce<Result<Void, Error>>
    let closed = ScopedWaiter()
    private struct Queue {
        var frames: [(data: Data, receipt: Receipt)] = []
        var bytes = 0
        var offset = 0
    }
    private let queue = Mutex(Queue())
    private let source: any DispatchSourceWrite
    private let fd: Int32
    private let failed: @Sendable () -> Void
    var isClosed: Bool { source.isCancelled }

    init(handle: FileHandle, failed: @escaping @Sendable () -> Void) throws {
        let owned = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard owned >= 0 else { throw AgentACPClient.Failure.unavailable }
        let flags = fcntl(owned, F_GETFL)
        guard flags >= 0, fcntl(owned, F_SETFL, flags | O_NONBLOCK) == 0, fcntl(owned, F_SETNOSIGPIPE, 1) == 0 else {
            Darwin.close(owned)
            throw AgentACPClient.Failure.unavailable
        }
        do { try handle.close() } catch { Darwin.close(owned); throw error }
        fd = owned
        self.failed = failed
        source = DispatchSource.makeWriteSource(fileDescriptor: owned, queue: DispatchQueue(label: "nativeagent.stdin.\(owned)"))
        source.setCancelHandler { [closed] in Darwin.close(owned); closed.resume() }
        source.setEventHandler { [weak self] in self?.drain() }
    }

    static func frame(_ value: JSONValue, limit: Int = AgentLineProcess.lineLimit) throws -> Data {
        var data = try value.serializedData(pretty: false)
        guard data.count <= limit else { throw AgentACPClient.Failure.inputLimit }
        data.append(10)
        return data
    }

    @discardableResult
    func submit(_ data: Data, receipt: Receipt = Receipt()) throws -> Receipt {
        try queue.withLock { q in
            try Task.checkCancellation()
            guard receipt.isPending else { throw CancellationError() }
            guard !source.isCancelled else { throw AgentACPClient.Failure.interrupted }
            guard data.count <= AgentLineProcess.lineLimit + 1 - q.bytes else { throw AgentACPClient.Failure.inputLimit }
            if q.frames.isEmpty { source.resume() }
            q.frames.append((data, receipt))
            q.bytes += data.count
        }
        return receipt
    }

    func send(_ data: Data) async throws {
        let receipt = Receipt()
        try await withTaskCancellationHandler {
            try submit(data, receipt: receipt)
            try await receipt.wait().get()
        } onCancel: { self.retire([receipt]) }
    }

    @discardableResult
    func retire(_ receipts: [Receipt]) -> Bool {
        let (retired, partial) = queue.withLock { q in
            var retired = false
            for receipt in receipts {
                let index = q.frames.firstIndex(where: { $0.receipt === receipt })
                if index == 0, q.offset > 0 {
                    close(&q, partialCause: CancellationError())
                    return (true, true)
                }
                guard receipt.resume(.failure(CancellationError())) else { continue }
                retired = true
                guard let index else { continue }
                q.bytes -= q.frames.remove(at: index).data.count
                if q.frames.isEmpty { source.suspend() }
            }
            return (retired, false)
        }
        if partial { failed() }
        return retired
    }

    private func write(_ data: Data, from offset: Int) throws -> Int {
        while true {
            let count = unsafe data.withUnsafeBytes { unsafe Darwin.write(fd, $0.baseAddress!.advanced(by: offset), $0.count - offset) }
            if count > 0 { return count }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { return 0 }
            throw AgentACPClient.Failure.interrupted
        }
    }

    private func drain() {
        let broken = queue.withLock { q in
            guard let frame = q.frames.first else { return false }
            do { q.offset += try write(frame.data, from: q.offset) }
            catch { close(&q); return true }
            if q.offset == frame.data.count {
                q.frames.removeFirst()
                q.bytes -= frame.data.count
                q.offset = 0
                if q.frames.isEmpty { source.suspend() }
                frame.receipt.resume(.success(()))
            }
            return false
        }
        if broken { failed() }
    }

    func interrupt(_ frames: [(Data, Receipt?)]) throws {
        try queue.withLock { q in
            defer { close(&q) }
            guard !source.isCancelled else { throw AgentACPClient.Failure.interrupted }
            for (frame, prior) in frames {
                if let prior, !q.frames.contains(where: { $0.receipt === prior }) { continue }
                guard q.offset == 0, try write(frame, from: 0) == frame.count else { throw AgentACPClient.Failure.interrupted }
            }
        }
    }

    private func close(_ q: inout Queue, partialCause: any Error = AgentACPClient.Failure.interrupted) {
        guard !source.isCancelled else { return }
        if q.frames.isEmpty { source.resume() }
        source.cancel()
        for (index, frame) in q.frames.enumerated() {
            let error: any Error = index == 0 && q.offset > 0 ? AgentPipePartialWrite(cause: partialCause) : AgentACPClient.Failure.interrupted
            frame.receipt.resume(.failure(error))
        }
        q.frames.removeAll()
        q.bytes = 0
    }

    func close() { queue.withLock { close(&$0) } }
    deinit { close() }
}
