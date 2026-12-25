import Foundation
// Blueprint: | `MobileHelpers.swift` | Revisioned helper edits and reading copies, each contact's row and thread carrying its rising revision and each message its standing; explicit Fast intent |

public struct MobileHelpersSnapshot: Codable, Sendable {
    public var experienceRevision: Int? = 1
    public var helpers: [MobileHelperRow] = []
    public var agents: [MobileAgentRow] = []
    public var truncated = false
    public init() {}
}

public struct MobileHelperRow: Codable, Identifiable, Sendable {
    public var revision: Double? = nil
    public var resultID: String? = nil
    public var resultPreview: String? = nil
    public var standing: String? = nil
    public var id: UUID
    public var name: String
    public var status: String
    public var paused: Bool
    public var canPause: Bool
    public init(id: UUID, name: String, status: String, paused: Bool, canPause: Bool) {
        self.id = id; self.name = name; self.status = status
        self.paused = paused; self.canPause = canPause
    }
}

public struct MobileAgentRow: Codable, Identifiable, Sendable, Equatable {
    public var summary: Self {
        var row = self
        row.experienceIDs = experiences?.map(\.id) ?? experienceIDs
        row.experiences = nil
        return row
    }
    public var experiences: [Experience]? = nil
    public var experienceIDs: [String]? = nil
    public var id: String
    public var name: String
    public var via: String
    public var lastExchange: String
    public var status: String
    public var sendRestriction: String?
    public var stateLine: String? = nil
    public var lastActivityAt: Double? = nil
    public var revision: Int64? = nil
    public var unread: String? = nil
    public init(id: String, name: String, via: String, lastExchange: String, status: String, sendRestriction: String? = nil) {
        self.id = id; self.name = name; self.via = via
        self.lastExchange = lastExchange; self.status = status
        self.sendRestriction = sendRestriction
    }
}

public struct MobileAgentThread: Codable, Sendable {
    public var experienceRevision: Int? = 1
    public var agent: MobileAgentRow
    public var lines: [MobileAgentLine]
    public var truncated: Bool
    public var messageFacts: PartFace.Value?
    public init(agent: MobileAgentRow, lines: [MobileAgentLine], truncated: Bool) {
        self.agent = agent; self.lines = lines; self.truncated = truncated
    }
}

public struct MobileAgentLine: Codable, Identifiable, Sendable {
    public var id: String
    public var speaker: String
    public var text: String
    public var at: Double
    public var standing: ContactMessageStanding? = nil
    public init(id: String, speaker: String, text: String, at: Double) {
        self.id = id; self.speaker = speaker; self.text = text; self.at = at
    }
}
