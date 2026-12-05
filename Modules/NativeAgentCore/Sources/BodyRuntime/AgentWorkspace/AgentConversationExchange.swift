import Foundation
import PersistenceCore
// Blueprint: | `AgentConversationExchange.swift` | Retain a contact exchange and its delivery evidence |

public struct AgentConversationExchange: Codable, Sendable, Equatable {
    public var lifeID: String?
    public var id: String
    /// Bind the protocol's opaque message identity once; it is independent of the operation UUID.
    public var messageID: String?
    var protocolConversationID: String?
    var taskID: String?
    public var sentAt: Date
    var scopeSessionID: String?
    public var prompt: String?
    public var reply: String?
    /// Keep the shelf binding across subsequent sends.
    public var resultID: UUID?
    public var partialReply: String?
    public var promptTruncated: Bool
    public var replyTruncated: Bool
    public var phase: String
    public var status: String
    /// User-typed sends must not start an agent turn on reply.
    public var byPerson: Bool?
    public var settledAt: Date?
    var deliveredAt: Date?
    var recipientEvidence: JSONValue?
    var replyEvidenceID: String?
    public var firstActivityAt: Date?
    /// The card this send waits on, kept so a decision made after the record moved on to a newer send still settles this one.
    public var approvalId: String?

    package init(id: String,
                 sentAt: Date,
                 prompt: String? = nil,
                 reply: String? = nil,
                 promptTruncated: Bool,
                 replyTruncated: Bool,
                 phase: String,
                 status: String,
                 byPerson: Bool? = nil,
                 settledAt: Date? = nil,
                 firstActivityAt: Date? = nil) {
        self.id = id
        self.sentAt = sentAt
        self.prompt = prompt
        self.reply = reply
        self.promptTruncated = promptTruncated
        self.replyTruncated = replyTruncated
        self.phase = phase
        self.status = status
        self.byPerson = byPerson
        self.settledAt = settledAt
        self.firstActivityAt = firstActivityAt
    }

}
