// Blueprint: | `CanonicalToolRisk.swift` | Order and decode advisory tool risks |

/// Risk metadata is advisory and never substitutes for effect-time authorization.
public enum CanonicalToolRisk: String, Sendable, Codable, Comparable {
    case low
    case medium
    case high
    case critical
    case unavailable

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        case .critical: 3
        case .unavailable: 4
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }
}
