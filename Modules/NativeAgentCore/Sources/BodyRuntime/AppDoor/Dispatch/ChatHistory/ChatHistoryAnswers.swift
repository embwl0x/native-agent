import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ChatHistoryAnswers.swift` | The saved message every chat read answers and takes, with who its words came from, and the search, the digest of a conversation and the coverage around it |

struct HeardFrom: Codable, Sendable {
    var agent: String?
    var agentID: String?
    var steeredBy: [String]?
    var untrustedRemoteData: Bool?
    var whose: [String]?
}

protocol HeardMessage {
    var agent: String? { get set }
    var agentID: String? { get set }
    var steeredBy: [String]? { get set }
    var untrustedRemoteData: Bool? { get set }
    var whose: [String]? { get set }
}

extension HeardMessage {
    mutating func hear(_ heard: HeardFrom) {
        (agent, agentID, steeredBy) = (heard.agent, heard.agentID, heard.steeredBy)
        (untrustedRemoteData, whose) = (heard.untrustedRemoteData, heard.whose)
    }
}

struct TurnBasis: Sendable {
    static let none = Self(turnID: nil, outcomes: nil, isUnread: false)

    let turnID: String?
    let outcomes: [String]?
    let isUnread: Bool
}

struct NearbyMessage: DoorAnswer, HeardMessage {
    var messageID: String?
    var sessionID: String?
    let role: String
    let timestamp: String?
    let preview: String
    var truncated: Bool?
    var messageIndex: Int?
    var author: String?
    var authorRoute: String?
    var agent: String?
    var agentID: String?
    var steeredBy: [String]?
    var untrustedRemoteData: Bool?
    var whose: [String]?
    var basedOn: [String]?
    var basedOnUnread: Bool?
    var readLocator: DoorRead?
}

struct SavedMessage: DoorThing, HeardMessage {
    static let kind = "message"
    static let identity = "message_id"
    static let beside = ["session_id": ["session_id"]]

    var messageID: String?
    var sessionID: String?
    var role: String?
    var timestamp: String?
    var text: String?
    var preview: String?
    var sessionTitle: String?
    var previewIsText: Bool?
    var turnID: String?
    var author: String?
    var authorRoute: String?
    var attribution: JSONValue?
    var origin: JSONValue?
    var authorship: String?
    var pointedAt: String?
    var heardTo: String?
    var agent: String?
    var agentID: String?
    var steeredBy: [String]?
    var untrustedRemoteData: Bool?
    var whose: [String]?
    var basedOn: [String]?
    var basedOnUnread: Bool?
    var messageIndex: Int?
    var messageIndexNote: String?
    var score: Double?
    var rankingBasis: String?
    var sessionCreatedAt: String?
    var evidenceType: String?
    var receiptCoverage: String?
    var readLocator: DoorRead?
    var exchange: ExchangeContext?
    var surroundingMessages: [NearbyMessage]?
    var hasMore: Bool?
    var nextOffset: Int?
    var offset: Int?
    var returnedCharacters: Int?
    var totalCharacters: Int?
    var rows: Int?
    var unreadableLines: Int?
    var unreadableNote: String?
    var alsoInSessions: [String]?
    var sessionAmbiguous: Bool?
    var note: String?
    var coverage: HistoryCoverage?
    var coverageNote: String?

    mutating func page(_ words: String, input: ReadChatMessageArgs, reach: Reach) -> String {
        let total = words.count, start = min(max(0, input.offset ?? 0), total)
        let length = min(total - start, reach.rows(input.limit, usual: 8_000, most: 16_000))
        let end = start + length
        let page = String(words.dropFirst(start).prefix(length))
        (text, offset, returnedCharacters, totalCharacters) = (page, start, length, total)
        (hasMore, nextOffset) = (end < total, end < total ? end : nil)
        return page
    }

    mutating func base(on basis: TurnBasis, includeTurn: Bool = true) {
        turnID = includeTurn ? basis.turnID : nil
        basedOn = basis.outcomes
        basedOnUnread = basis.isUnread ? true : nil
    }
}

struct ExchangeContext: DoorAnswer {
    var request: String?
    var answer: String?
    var replyQuotes: [String]?
    var replyMessageID: String?
    var replyAt: String?
    var file: String?
    var openCurrentFile: DoorRead?
    var act: String?
    var incomplete: Bool?
}

struct HistoryCoverage: DoorAnswer {
    let complete: Bool
    let scope: String
    var scopeResolutionFailed: Bool?
    let directoryListingFailed: Bool
    let unreadableSessionCount: Int
    var missingSessionCount: Int?
    let malformedRowCount: Int
    var invalidShapeRowCount: Int?
    var undatedMatchesExcluded: Int?
}

struct ConversationDigest: DoorAnswer {
    struct Own: Codable, Sendable, HeardMessage {
        let messageID: String?
        let timestamp: String
        let preview: String
        var agent: String?
        var agentID: String?
        var steeredBy: [String]?
        var untrustedRemoteData: Bool?
        var whose: [String]?
    }

    let sessionID: String
    let title: String?
    var messageCount: Int?
    var firstMessageAt: String?
    var lastMessageAt: String?
    var ownMessageCount: Int?
    var ownMessages: [Own]?
}

struct ChatSearch: DoorAnswer {
    var hits: [SavedMessage]
    var conversations: [ConversationDigest]?
    let hitCount: Int
    let returnedCount: Int
    let hasMore: Bool
    var nextCall: DoorCall?
    var nextOffset: Int?
    let offset: Int
    let query: String
    let mode: String
    let scope: String
    let phase: String
    let sort: String
    var author: String?
    var before: String?
    var after: String?
    let searchedSessionCount: Int
    let coverage: HistoryCoverage
    var coverageNote: String?
    var evidenceType: String?
    var receiptCoverage: String?
    var selectionPolicy: String?
    var dateQueryNote: String?
    var searchHint: String?
    var currentSessionID: String?
    var previousSessionID: String?

    var standing: String { coverage.scopeResolutionFailed == true ? "unavailable" : "ok" }
}
