// Blueprint: | `SecurityReceiptSummary.swift` | Summarize a security receipt |

public struct SecurityReceiptSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var at: String
    public var tool: String
    public var surface: String
    public var decision: SecurityToolDecision
    public var risk: String
    public var reason: String
    public var fullMacYoloAuthority: FullMacYoloAuthorityState?
    public var commandSignatureVerified: Bool?
}
