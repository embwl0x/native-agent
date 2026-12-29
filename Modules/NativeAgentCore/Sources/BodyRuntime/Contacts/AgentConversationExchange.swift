import Foundation
import PersistenceCore
// Blueprint: | `AgentConversationExchange.swift` | One contact exchange: what was sent, what came back, each by its words or by the transcript row that holds them, and its delivery evidence |

public struct AgentConversationExchange: Codable, Sendable, Equatable {
    public var lifeID: String?
    public var id: String
    public var messageID: String?
    var protocolConversationID: String?
    var taskID: String?
    public var sentAt: Date
    var scopeSessionID: String?
    var turn: String?
    var ownWork: Bool?
    public var prompt: String?
    public var reply: String?
    var promptRow: Said?
    public var replyRow: Said?
    var words: Words?
    public var resultID: UUID?
    public var partialReply: String?
    public var promptTruncated: Bool
    public var replyTruncated: Bool
    public var phase: String
    public var status: String
    public var byPerson: Bool?
    public var expectsReply: Bool?
    public var settledAt: Date?
    var deliveredAt: Date?
    var recipientEvidence: JSONValue?
    var replyEvidenceID: String?
    var sentRow: AgentConversationSentRow?
    public var firstActivityAt: Date?
    public var approvalId: String?
    var replaces: String?
    var personMessageID: String?
    var left: Bool?
    var heard: Bool?
    var peerRefused: Bool?
    var why: String?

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
