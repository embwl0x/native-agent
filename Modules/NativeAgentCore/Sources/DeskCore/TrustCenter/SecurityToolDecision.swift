// Blueprint: | `SecurityToolDecision.swift` | Allow, ask and block decision values |

public enum SecurityToolDecision: String, Codable, Sendable, Equatable, CaseIterable {
    case allow
    case ask
    case block

    package var catalogAutonomy: String {
        switch self {
        case .allow: "auto"
        case .ask: "confirm"
        case .block: "blocked"
        }
    }
}
