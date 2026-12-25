import Foundation
// Blueprint: | `AgentConversationNotice.swift` | Carry a contact notice into its continuation |

public struct AgentConversationNotice: Codable, Sendable, Equatable {
    public var event: String
    public var text: String
    public var undelivered: String?
    public init(event: String, text: String) { self.event = event; self.text = text }
}
