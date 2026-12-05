import Foundation
// Blueprint: | `EventDeadlineLoopRunner.swift` | Deadline-driven loop port and duration conversion |

/// Events carry normal work and the organ's own deadline crosses persisted eligibility; it never manufactures intent or provider work. An organ with
/// `wake: .onChange` has nothing else; one whose nature is also a rhythm declares `.every`.
public protocol EventDeadlineLoopRunner: LoopRunner {
    /// Events carry no authority or payload; reread the canonical owner on each tick.
    func physiologyEvents() -> AsyncStream<Void>
    /// Return nil without a future crossing; reconcile already-due dates once rather than rescheduling a spin loop.
    func nextMeaningfulDeadline(after now: Date) async -> Date?
}

internal func timeoutNanoseconds(_ seconds: TimeInterval) -> UInt64 {
    let nanoseconds = seconds * 1_000_000_000
    guard nanoseconds > 0 else { return 0 }
    // Double(UInt64.max) rounds UP to 2^64, which cannot be converted.
    guard nanoseconds < Double(UInt64.max) else { return UInt64.max }
    return UInt64(nanoseconds)
}
