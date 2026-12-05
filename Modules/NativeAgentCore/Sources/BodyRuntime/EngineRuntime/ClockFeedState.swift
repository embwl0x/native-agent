import DeskCore
// Blueprint: | `ClockFeedState.swift` | Current clock rows or clock-read failure |

public enum ClockFeedState: Equatable, Sendable {
    case current([OneClock.Time])
    case unavailable(String)

    public var failureDetail: String? {
        switch self {
        case .current: nil
        case .unavailable(let detail): "The clock's times are unavailable: \(detail)"
        }
    }
}
