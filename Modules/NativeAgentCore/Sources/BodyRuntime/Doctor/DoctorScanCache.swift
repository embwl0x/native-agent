import Foundation
import NativeAgentShared
// Blueprint: | `DoctorScanCache.swift` | Reuse fresh scan results with their measurement time |

actor DoctorScanCache {
    private let latest = LatestRead()
    private var cached: (result: CheckResult, at: Date)?
    private let ttl: TimeInterval

    init(ttl: TimeInterval = 60) {
        self.ttl = ttl
    }

    func read(_ measure: @Sendable (Date) async -> CheckResult) async -> CheckResult {
        let now = Date()
        if let cached, now.timeIntervalSince(cached.at) < ttl { return cached.result }
        return await latest.read({ await measure(now) }, publish: { result in
            cached = (result, now)
        })
    }
}
