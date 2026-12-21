import Foundation
// Blueprint: | `EventDeadlineLoopRunner.swift` | Deadline-driven loop port and duration conversion |

public protocol EventDeadlineLoopRunner: LoopRunner {
    var reconcileBeforeDeadline: Bool { get }
    func physiologyEvents() -> AsyncStream<Void>
    func nextMeaningfulDeadline(after now: Date) async -> Date?
}

extension EventDeadlineLoopRunner {
    public var reconcileBeforeDeadline: Bool { false }
}

internal func timeoutNanoseconds(_ seconds: TimeInterval) -> UInt64 {
    let nanoseconds = seconds * 1_000_000_000
    guard nanoseconds > 0 else { return 0 }
    guard nanoseconds < Double(UInt64.max) else { return UInt64.max }
    return UInt64(nanoseconds)
}
