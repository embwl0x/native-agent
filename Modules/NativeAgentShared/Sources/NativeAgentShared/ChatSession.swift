// Blueprint: | `ChatSession.swift` | Saved chat session identity and thread metadata |

public struct ChatSession: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    /// TranscriptsFacade resolves display titles; canonical index rows omit this field and decode with `title`.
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
    /// Monotonic transcript write/clear generation; never clock-derived, nil on unversioned rows.
    public var transcriptGeneration: Int? = nil
    /// Only the creator corrects conversation kind; Transcripts' SessionConversation owns its read rule.
    public var threadKind: String? = nil
    public var helperID: String? = nil
    /// Engine classification; the phone never infers bridge provenance from titles or reclassifies sources.
    public var isWorkingConversation: Bool? = nil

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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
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
        isWorkingConversation = try c.decodeIfPresent(Bool.self, forKey: .isWorkingConversation)
    }
}

public extension ChatSession {
    /// Display and persistence share this exact default title for new sessions.
    static let placeholderTitle = "New Chat"
}
