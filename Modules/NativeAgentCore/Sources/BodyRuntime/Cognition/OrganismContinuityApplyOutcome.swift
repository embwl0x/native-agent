import MindCore
// Blueprint: | `OrganismContinuityApplyOutcome.swift` | Report the applied continuity state and its outcome |

public enum OrganismContinuityApplyStatus: String, Sendable, Equatable {
    case applied
    case organismDisabled = "organism_disabled"
    case persistenceFailed = "persistence_failed"
}

public struct OrganismContinuityApplyOutcome: Sendable, Equatable {
    public var status: OrganismContinuityApplyStatus
    public var snapshot: OrganismSnapshot
    public var error: String?

    public var applied: Bool { status == .applied }
}
