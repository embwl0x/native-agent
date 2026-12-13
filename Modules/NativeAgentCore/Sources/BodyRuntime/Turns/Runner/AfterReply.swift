import NativeAgentCore
import Synchronization
// Blueprint: | `AfterReply.swift` | Release and settle private work after a saved reply or abandonment |

public final class AfterReply: Sendable {
    final class Flight: Sendable {
        let started = Atomic(false)
        let settled = ScopedWaiter()
        let completion = Mutex<Completion?>(nil)
    }
    let flight = Flight()
    struct Completion: Sendable {
        let run: @Sendable () async -> Void
    }
    func onSettled(_ finish: @escaping @Sendable () async -> Void) {
        flight.completion.withLock { $0 = Completion(run: finish) }
    }
    private struct Recording: Sendable {
        let run: @Sendable () async -> Void
    }
    private let recording = Mutex<Recording?>(nil)
    var recordsMemory: Bool { recording.withLock { $0 != nil } }
    func beforeStart(_ record: @escaping @Sendable () async -> Void) {
        recording.withLock { $0 = Recording(run: record) }
    }
    public func start() async {
        guard !flight.started.exchange(true, ordering: .acquiringAndReleasing) else { return }
        if let record = recording.withLock({ $0 }) { await record.run() }
        flight.settled.resume()
    }
    deinit { flight.settled.resume() }
}
