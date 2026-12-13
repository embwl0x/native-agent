import Synchronization
// Blueprint: | `ICloudConflatedSender.swift` | Phone progress mailbox and awaited sender closure. |

final class ICloudConflatedSender: Sendable {
    private typealias Send = @Sendable () async -> Void
    private final class Mailbox: Sendable {
        let state = Mutex((closed: false, pending: [String: Send]()))
    }
    private let mailbox = Mailbox()
    private let signal: AsyncStream<Void>.Continuation
    private let worker: Task<Void, Never>

    init() {
        let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.signal = signal
        let mailbox = mailbox
        worker = Task {
            for await _ in signals {
                let pending = mailbox.state.withLock { state in
                    let pending = state.pending
                    state.pending.removeAll()
                    return pending
                }
                for key in pending.keys.sorted() {
                    guard !mailbox.state.withLock({ $0.closed }) else { return }
                    await pending[key]?()
                }
            }
        }
    }

    func submit(key: String, send: @escaping @Sendable () async -> Void) {
        let queued = mailbox.state.withLock { state in
            guard !state.closed else { return false }
            state.pending[key] = send
            return true
        }
        if queued { signal.yield(()) }
    }

    func close() {
        mailbox.state.withLock { state in state.closed = true; state.pending.removeAll() }
        signal.finish()
    }

    func finish() async {
        close()
        await worker.value
    }

    deinit { signal.finish() }
}
