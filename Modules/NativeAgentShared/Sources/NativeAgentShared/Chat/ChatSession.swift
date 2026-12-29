import Foundation
// Blueprint: | `ChatSession.swift` | Saved chat session identity and thread metadata |

public struct ChatSession: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var titleFollows: Bool?
    public var displayTitle: String
    public var source: String?
    public var sourceKey: String?
    public var createdAt: String
    public var updatedAt: String?
    public var archived: Bool?
    public var messageCount: Int?
    public var firstMessageAt: String? = nil
    public var lastMessageAt: String? = nil
    public var lastMessagePreview: String?
    public var summary: String?
    public var parentSessionId: String? = nil
    public var rootSessionId: String? = nil
    public var forkedAtMessageId: String? = nil
    public var projectSpaceId: String? = nil
    public var worktreePath: String? = nil
    public var providerId: String? = nil
    public var modelId: String? = nil
    public var transcriptGeneration: Int? = nil
    public var threadKind: String? = nil
    public var helperID: String? = nil
    public var isWorkingConversation: Bool? = nil
    public var workOpening: WorkOpening?

    public struct WorkOpening: Codable, Hashable, Sendable {
        public let session: String
        public let run: String
        public let message: String?

        public init(session: String, run: String, message: String?) {
            (self.session, self.run, self.message) = (session, run, message)
        }
    }

    public static func opening(of room: String, among sessions: [ChatSession]) -> TranscriptQuietLine? {
        guard let link = sessions.first(where: { $0.id == room })?.workOpening else { return nil }
        guard let id = link.message, !id.isEmpty, !id.contains("/"),
              sessions.contains(where: { $0.id == link.session && $0.archived != true && $0.helperID == nil && $0.messageCount != 0 }) else {
            return TranscriptQuietLine(id: "work-opening", words: "I can’t open the original exchange here.")
        }
        return TranscriptQuietLine(id: "work-opening", words: "What started this work", place: "message:" + link.session + "/" + id)
    }

    public init(
        id: String, title: String, source: String? = nil, sourceKey: String? = nil,
        createdAt: String, updatedAt: String? = nil, archived: Bool? = nil,
        messageCount: Int? = nil, lastMessagePreview: String? = nil, summary: String? = nil,
        parentSessionId: String? = nil, rootSessionId: String? = nil,
        forkedAtMessageId: String? = nil, projectSpaceId: String? = nil,
        worktreePath: String? = nil, providerId: String? = nil, modelId: String? = nil,
        transcriptGeneration: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.displayTitle = title
        self.source = source
        self.sourceKey = sourceKey
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.archived = archived
        self.messageCount = messageCount
        self.lastMessagePreview = lastMessagePreview
        self.summary = summary
        self.parentSessionId = parentSessionId
        self.rootSessionId = rootSessionId
        self.forkedAtMessageId = forkedAtMessageId
        self.projectSpaceId = projectSpaceId
        self.worktreePath = worktreePath
        self.providerId = providerId
        self.modelId = modelId
        self.transcriptGeneration = transcriptGeneration
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, displayTitle, source, sourceKey, createdAt, updatedAt, archived, messageCount
        case firstMessageAt, lastMessageAt, lastMessagePreview, summary, parentSessionId, rootSessionId
        case forkedAtMessageId, projectSpaceId, worktreePath, providerId, modelId, transcriptGeneration
        case threadKind, helperID, isWorkingConversation, workOpening
    }

    private enum IndexKey: String, CodingKey { case titleFollows }
    public static let titleFollowsKey = IndexKey.titleFollows.rawValue

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        titleFollows = try decoder.container(keyedBy: IndexKey.self).decodeIfPresent(Bool.self, forKey: .titleFollows)
        displayTitle = try c.decodeIfPresent(String.self, forKey: .displayTitle) ?? title
        source = try c.decodeIfPresent(String.self, forKey: .source)
        sourceKey = try c.decodeIfPresent(String.self, forKey: .sourceKey)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived)
        messageCount = try c.decodeIfPresent(Int.self, forKey: .messageCount)
        firstMessageAt = try c.decodeIfPresent(String.self, forKey: .firstMessageAt)
        lastMessageAt = try c.decodeIfPresent(String.self, forKey: .lastMessageAt)
        lastMessagePreview = try c.decodeIfPresent(String.self, forKey: .lastMessagePreview)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        parentSessionId = try c.decodeIfPresent(String.self, forKey: .parentSessionId)
        rootSessionId = try c.decodeIfPresent(String.self, forKey: .rootSessionId)
        forkedAtMessageId = try c.decodeIfPresent(String.self, forKey: .forkedAtMessageId)
        projectSpaceId = try c.decodeIfPresent(String.self, forKey: .projectSpaceId)
        worktreePath = try c.decodeIfPresent(String.self, forKey: .worktreePath)
        providerId = try c.decodeIfPresent(String.self, forKey: .providerId)
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        transcriptGeneration = try c.decodeIfPresent(Int.self, forKey: .transcriptGeneration)
        threadKind = try c.decodeIfPresent(String.self, forKey: .threadKind)
        helperID = try c.decodeIfPresent(String.self, forKey: .helperID)
        workOpening = try c.decodeIfPresent(WorkOpening.self, forKey: .workOpening)
        isWorkingConversation = try c.decodeIfPresent(Bool.self, forKey: .isWorkingConversation)
    }
}

public extension ChatSession {
    static func recentFirst<Row>(_ rows: [Row], by stamp: (Row) -> String?, ties: (Row, Row) -> Bool = { _, _ in false }) -> [Row] {
        let dated = rows.map { (row: $0, at: NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(stamp($0))) }
        return dated.sorted { lhs, rhs in
            if lhs.at == rhs.at { return ties(lhs.row, rhs.row) }
            guard let left = lhs.at else { return false }
            guard let right = rhs.at else { return true }
            return left > right
        }.map(\.row)
    }

    static let placeholderTitle = "New Chat"
}

public extension Array where Element == ChatSession {
    func recentFirst(preferLastMessage: Bool = false, ties: (ChatSession, ChatSession) -> Bool = { _, _ in false }) -> Self {
        ChatSession.recentFirst(self, by: {
            (preferLastMessage ? $0.lastMessageAt : nil) ?? $0.updatedAt ?? $0.createdAt
        }, ties: ties)
    }
}
