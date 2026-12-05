import Foundation
// Blueprint: | `ProgramProgressWindow.swift` | Progress window for an authored program invocation |

/// The supervisor and JSC enforce independently but must share one monotonic renewal, host-wait and deadline policy.
public struct ProgramProgressWindow: Sendable {
    public let seconds: Double
    private var last: ContinuousClock.Instant = .now
    public init(seconds: Double) { self.seconds = seconds }
    public var deadline: ContinuousClock.Instant { last.advanced(by: .seconds(seconds)) }
    public mutating func renew() { last = .now }
    public mutating func resume(after started: ContinuousClock.Instant) {
        last = last.advanced(by: max(last, started).duration(to: .now))
    }
}
