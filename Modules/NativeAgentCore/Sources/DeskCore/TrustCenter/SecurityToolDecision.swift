// Blueprint: | `SecurityToolDecision.swift` | Allow, ask and block decision values |

public enum SecurityToolDecision: String, Codable, Sendable, Equatable {
    case allow
    case ask
    case block
}
