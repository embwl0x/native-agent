import NativeAgentCore
import PersistenceCore
// Blueprint: | `SecurityToolEnvelope.swift` | Record effect-time trust and security evidence |

public struct SecurityToolEnvelope: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var createdAt: String
    public var tool: String
    public var surface: String
    public var origin: SecurityOriginContext
    public var originTrusted: Bool
    public var originTrustReason: String
    public var capabilities: CapabilitySet
    public var risk: String
    public var autonomyLevel: PermissionLaw.Verdict
    public var fullMacYoloAuthority: FullMacYoloAuthorityState
    public var decision: SecurityToolDecision
    public var allowed: Bool
    public var requiresApproval: Bool
    public var reasons: [SecurityReason]
    public var primaryReason: String { SecurityReason.firstCause(in: reasons) }
    public var redactedInputPreview: JSONValue
    public var auditReceiptsEnabled: Bool
    public var autonomyReason: String? = nil
    public var remedy: JSONValue? = nil
    public var why: SecurityWhy? = nil
    public var overruled: SecurityWhy? = nil
    public var overruledStanding: String? = nil
    public var card: String? = nil
    public var cardUnavailable: Bool? = nil

    public var hasSideEffects: Bool {
        !capabilities.isDisjoint(with: .sideEffecting)
    }
}
