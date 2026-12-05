// Blueprint: | `AutonomyDecision.swift` | Autonomy gate verdict and its reason |

public enum AutonomyDecision: Sendable, Equatable {
    case allow
    case requireApproval(reason: String)
    case deny(reason: String)
}
