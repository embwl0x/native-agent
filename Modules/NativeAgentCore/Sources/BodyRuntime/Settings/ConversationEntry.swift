import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ConversationEntry.swift` | `ConversationEntry`: a conversation as chat.list finds it and every chat action takes and answers it; `ConversationList`, `ConversationExport`, `RepliesStopped`: the conversations whose reply a stop ended |

struct ConversationEntry: DoorThing {
    static let kind = "conversation"
    static let identity = "session_id"

    let sessionID: String
    let title: String
    var lastActive: String?
    var today: String?
    var running: Bool?
    var pinned: Bool?
    var archived: Bool?
    var messageCount: Int?
    var createdAt: String?
    var firstMessageAt: String?
    var lastMessageAt: String?

    init(sessionID: String, title: String) {
        self.sessionID = sessionID
        self.title = title
    }

    init(_ row: ChatSession, pinned: Bool, running: Bool, today: String?) {
        self.init(sessionID: row.id, title: BridgeRoutingPrefix.stripping(row.title))
        lastActive = row.updatedAt ?? row.createdAt
        self.today = today
        self.running = running
        self.pinned = pinned
        archived = row.archived == true
        messageCount = row.messageCount
        createdAt = row.createdAt
        firstMessageAt = row.firstMessageAt
        lastMessageAt = row.lastMessageAt
    }
}

struct ConversationList: DoorAnswer {
    let conversations: [ConversationEntry]
    let total: Int
    let offset: Int
    let nextOffset: Int?
}

struct ConversationExport: DoorAnswer {
    let path: String
    let sessionID: String
    let title: String
    let unavailableImages: [String]
}

struct RepliesStopped: DoorAnswer {
    let stopped: [ConversationEntry]
}
