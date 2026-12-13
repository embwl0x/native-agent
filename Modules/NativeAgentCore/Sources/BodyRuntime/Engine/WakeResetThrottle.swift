import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `WakeResetThrottle.swift` | Throttle and reset URLSession.shared on wake |

public final class WakeResetThrottle: Sendable {
    private let lastFire = Mutex(Date.distantPast)

    public init() {}

    public func shouldFire(now: Date = Date(), minimumInterval: TimeInterval = 30) -> Bool {
        lastFire.withLock { lastFire in
            if now < lastFire {
                lastFire = now
                return true
            }
            guard now.timeIntervalSince(lastFire) >= minimumInterval else { return false }
            lastFire = now
            return true
        }
    }

    @discardableResult
    public func handleWake(
        resetEffect: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { completion in
            URLSession.shared.reset(completionHandler: completion)
        },
        resetCompleted: @escaping @Sendable () -> Void = {
            ModuleLog.app("[wake] URLSession.shared reset after sleep")
        }
    ) -> Bool {
        guard shouldFire() else {
            ModuleLog.app("[wake] throttled — last fire was <30s ago, skipping URLSession reset")
            return false
        }
        resetEffect(resetCompleted)
        return true
    }
}
