// Blueprint: | `ConversationAnchorPin.swift` | Saved transcript anchor and viewport offset |

public struct ConversationAnchorPin: Sendable, Equatable, Codable {
    public let sessionId: String
    public let source: String
    public let updatedAt: String
    public init(sessionId: String, source: String, updatedAt: String) {
        self.sessionId = sessionId; self.source = source; self.updatedAt = updatedAt
    }
    public var cleanSessionId: String? { sessionId.isEmpty ? nil : sessionId }
}
