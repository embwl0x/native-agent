import Foundation
import NativeAgentShared
// Blueprint: | `ActionResponseWaiters.swift` | Signed action-response wait, arrival and settlement |

@MainActor
final class ActionResponseWaiters {
    static let shared = ActionResponseWaiters()

    private var waiters: [String: [UUID: ScopedWaiter]] = [:]
    private var arrived: Set<String> = []
    private var armed: Set<String> = []

    private var unhurried: Set<String> = []

    var isWaiting: Bool { !armed.isSubset(of: unhurried) }

    func arm(_ correlationID: String, hurried: Bool = true) {
        if !hurried { unhurried.insert(correlationID) }
        if armed.insert(correlationID).inserted { arrived.remove(correlationID) }
    }

    func disarm(_ correlationID: String) {
        armed.remove(correlationID)
        unhurried.remove(correlationID)
        arrived.remove(correlationID)
        for token in Array((waiters[correlationID] ?? [:]).keys) {
            resume(correlationID: correlationID, token: token)
        }
        waiters.removeValue(forKey: correlationID)
    }

    func signal(_ correlationID: String) {
        guard armed.contains(correlationID) else { return }
        arrived.insert(correlationID)
        for token in Array((waiters[correlationID] ?? [:]).keys) {
            resume(correlationID: correlationID, token: token)
        }
    }

    func consumeArrival(_ correlationID: String) {
        arrived.remove(correlationID)
    }

    func close() {
        for correlationID in Array(armed) { disarm(correlationID) }
    }

    @discardableResult
    func wait(_ correlationID: String) async -> Bool {
        if arrived.contains(correlationID) { return true }
        guard armed.contains(correlationID) else { return false }
        let token = UUID()
        guard !Task.isCancelled else { return false }
        let done = ScopedWaiter()
        waiters[correlationID, default: [:]][token] = done
        await done.park()
        let signalled = arrived.contains(correlationID)
        resume(correlationID: correlationID, token: token)
        return signalled
    }

    private func resume(correlationID: String, token: UUID) {
        guard let done = waiters[correlationID]?.removeValue(forKey: token) else { return }
        if waiters[correlationID]?.isEmpty == true {
            waiters.removeValue(forKey: correlationID)
        }
        done.resume()
    }
}
