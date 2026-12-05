// Blueprint: | `FullMacYoloAuthorityAssessment.swift` | Typed Full Mac admission state and reasons |

/// Origin-checked Full Mac may flatten ask/confirm, never explicit blocks or domain-owned boundaries such as TCC.
public enum FullMacYoloAuthorityState: String, Codable, Sendable, Equatable {
    case admitted
    case inactive
    case explicitlyBlocked = "explicitly_blocked"
    case untrustedOrigin = "untrusted_origin"
    case unavailable
}

public struct FullMacYoloAuthorityAssessment: Codable, Sendable, Equatable {
    public var state: FullMacYoloAuthorityState
    public var reason: String

    public init(state: FullMacYoloAuthorityState, reason: String) {
        self.state = state
        self.reason = reason
    }

    public var admitted: Bool { state == .admitted }
}
