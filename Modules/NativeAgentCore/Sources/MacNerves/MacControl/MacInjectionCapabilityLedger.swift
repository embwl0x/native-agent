import Foundation
// Blueprint: | `MacInjectionCapabilityLedger.swift` | Consume an expiring Mac injection capability at most once |

/// The process-global ledger makes one approval buy one injection across dispatchers, tasks and actors.
public actor MacInjectionCapabilityLedger {
    public static let shared = MacInjectionCapabilityLedger()

    private var consumedAt: [String: Date] = [:]

    public func consume(nonce: String, now: Date = Date()) -> Bool {
        prune(now: now)
        guard consumedAt[nonce] == nil else { return false }
        consumedAt[nonce] = now
        return true
    }

    /// Entries older than an hour exceed the two-minute TTL and only retain memory.
    private func prune(now: Date) {
        guard consumedAt.count > 256 else { return }
        for (nonce, stamp) in consumedAt where now.timeIntervalSince(stamp) > 3600 {
            consumedAt.removeValue(forKey: nonce)
        }
    }
}
