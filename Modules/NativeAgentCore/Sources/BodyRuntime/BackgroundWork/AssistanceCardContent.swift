// Blueprint: | `AssistanceCardContent.swift` | Assistance content supplied to background work |

/// Editable content only. Identity, action eligibility, saved scope and delivery
/// stay with the native card owner.
public struct AssistanceCardContent: Codable, Sendable {
    public let title: String
    public let summary: String
    public let detail: String
}
