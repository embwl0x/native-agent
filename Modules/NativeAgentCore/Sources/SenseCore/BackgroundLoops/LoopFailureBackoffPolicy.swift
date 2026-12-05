import Foundation
// Blueprint: | `LoopFailureBackoffPolicy.swift` | Bounds failure delay and derives the next available tick |

/// Share the retry curve, while each scheduler or Telegram deadline gate owns its counter and deadline.
public struct LoopFailureBackoffPolicy: Sendable, Equatable {
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var multiplier: Double
    public var jitterRange: ClosedRange<Double>

    public init(
        baseDelay: TimeInterval = 5,
        maxDelay: TimeInterval = 300,
        multiplier: Double = 2,
        jitterRange: ClosedRange<Double> = 0.8...1.2
    ) {
        self.baseDelay = max(0, baseDelay)
        self.maxDelay = max(0, maxDelay)
        self.multiplier = max(1, multiplier)
        self.jitterRange = jitterRange
    }

    public static let `default` = LoopFailureBackoffPolicy()

    /// Clamp after jitter as well as before it so maxDelay remains a hard ceiling.
    public func delay(
        forConsecutiveFailures failures: Int,
        jitter: (ClosedRange<Double>) -> Double
    ) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let exponent = Double(min(failures - 1, 64))
        let raw = min(maxDelay, baseDelay * pow(multiplier, exponent))
        return min(maxDelay, max(0, raw * jitter(jitterRange)))
    }
}
