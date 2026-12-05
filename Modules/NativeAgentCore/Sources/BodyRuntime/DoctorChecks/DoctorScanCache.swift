import Foundation
// Blueprint: | `DoctorScanCache.swift` | Reuse fresh scan results with their measurement time |

// Memoize off-turn readings across renders so opening Doctor does not repeatedly read the feed. A short lifetime permits fresh manual readings; cached rows
// retain their actual measurement age.
actor DoctorScanCache {
    private var cached: (result: CheckResult, at: Date)?
    private let ttl: TimeInterval

    init(ttl: TimeInterval = 60) {
        self.ttl = ttl
    }

    func fresh(now: Date) -> CheckResult? {
        guard let cached, now.timeIntervalSince(cached.at) < ttl else { return nil }
        return cached.result
    }

    func store(_ result: CheckResult, at moment: Date) {
        cached = (result, moment)
    }
}
