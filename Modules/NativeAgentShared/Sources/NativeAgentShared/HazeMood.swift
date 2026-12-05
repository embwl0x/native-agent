// Blueprint: | `HazeMood.swift` | Room haze opacity and speed by activity |

public enum HazeMood: Equatable, Sendable {
    case idle, busy, replying

    public var opacity: Float {
        switch self {
        case .idle: return 0.52
        case .busy: return 0.62
        case .replying: return 0.56
        }
    }

    public var speed: Float {
        switch self {
        case .idle: return 1
        case .busy: return 3.3
        case .replying: return 2
        }
    }
}
