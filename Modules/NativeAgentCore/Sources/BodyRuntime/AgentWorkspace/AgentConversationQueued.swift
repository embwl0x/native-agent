import Foundation
import PersistenceCore
// Blueprint: | `AgentConversationQueued.swift` | Retain a queued contact send and its delivery holds |

public struct AgentConversationQueued: Codable, Sendable, Equatable {
    public var lifeID: String?
    public var id: String
    /// This send's caller, independent of the conversation's active exchange.
    public var scopeSessionID: String?
    public var text: String
    public var queuedAt: Date
    public var byPerson: Bool?
    public var arguments: [String: JSONValue]?
    public var held: String?
    public var notSentReason: String? { waitingForMac == true ? nil : held }
    /// No Return was emitted. The conversation's release drain can unhold this send.
    public var waitingForMac: Bool?
    package init(id: String,
                 scopeSessionID: String,
                 text: String,
                 queuedAt: Date,
                 byPerson: Bool? = nil,
                 arguments: [String: JSONValue]? = nil,
                 held: String? = nil) {
        self.id = id
        self.scopeSessionID = scopeSessionID
        self.text = text
        self.queuedAt = queuedAt
        self.byPerson = byPerson
        self.arguments = arguments
        self.held = held
    }

}
