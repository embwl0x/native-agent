// Blueprint: | `TrustPolicyPresetPlan.swift` | Changes and evidence from a checked Trust preset plan |

public struct TrustPolicyPresetPlan: Equatable, Sendable {
    public enum Commit: Equatable, Sendable {
        case accessModeOnly
        case accessModeThenTrustPolicy
    }

    public let agentAccessMode: String
    public let permissionLevel: String
    public let autonomyDefault: String
    public let requireBackups: Bool
    public let outsideDefault: String
    public let developerMode: Bool
    public let commit: Commit
    public let requiresFullMacConfirmation: Bool
    /// Full Mac enables unattended work, Safe disables it, and Work/Builder leave it unchanged.
    public var enablesAutonomy: Bool? = nil
}
