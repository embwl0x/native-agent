import Foundation
// Blueprint: | `LoopRegistration.swift` | Interval, wake-driven and deadline registration shapes |

public enum LoopRegistration: Sendable {
    case enabled(any LoopRunner)
    case disabled(loopId: String, reason: String)
    case unreadable(loopId: String, error: String)

    public var loopId: String {
        switch self {
        case .enabled(let runner): runner.loopId
        case .disabled(let loopId, _), .unreadable(let loopId, _): loopId
        }
    }

    public var runner: (any LoopRunner)? {
        if case .enabled(let runner) = self { return runner }
        return nil
    }
}
