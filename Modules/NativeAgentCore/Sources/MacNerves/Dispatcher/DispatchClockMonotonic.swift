import Dispatch
// Blueprint: | `DispatchClockMonotonic.swift` | Monotonic elapsed time for native dispatch |

/// Use monotonic duration so wall-clock changes cannot distort native action timing.
enum DispatchClockMonotonic {
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static func elapsedMicros(since start: UInt64) -> Int {
        let endNs = DispatchTime.now().uptimeNanoseconds
        guard endNs > start else { return 0 }
        return Int((endNs - start) / 1000)
    }
}
