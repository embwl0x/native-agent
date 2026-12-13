// Blueprint: | `TrustPolicyPresetPlan.swift` | Changes and evidence from a checked Trust preset plan |

public struct TrustPolicyPresetPlan: Equatable, Sendable {
    public let agentAccessMode: String
    public let permissionLevel: String
    public let autonomyDefault: String
    public let requireBackups: Bool
    public let outsideDefault: String
    public let developerMode: Bool
    public let refreshAllAfterApply: Bool
    public let requiresFullMacConfirmation: Bool
    public var enablesAutonomy: Bool? = nil
}
