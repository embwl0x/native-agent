import PersistenceCore
// Blueprint: | `AgentThread.swift` | What reading, messaging and stopping an agent answer: the conversation's exchanges, one send's receipt and reply, a stop, and a contact's own reply landing |

struct AgentThread: DoorAnswer {
    struct Stop: Codable, Sendable {
        let state: String
        let detail: String
        let at: String
    }

    struct Queued: DoorAnswer {
        let id: String
        let text: String
        let state: String
        let detail: String
        let queuedAt: String
        let byPerson: Bool
        var terminal: Bool? = nil
        var sent: Bool? = nil
    }

    let exchanges: [SessionExchange]
    let clipped: Bool
    let nextCursor: String?
    var agent: String? = nil
    var agentID: String? = nil
    var conversation: String? = nil
    var state: String? = nil
    var canReply: Bool? = nil
    var canReplyDetail: String? = nil
    var detail: String? = nil
    var readAs: String? = nil
    var replyWith: JSONValue? = nil
    var queued: [Queued]? = nil
    var awaiting: JSONValue? = nil
    var live: JSONValue? = nil
    var stop: Stop? = nil
    var waitOutcome: String? = nil
    var waitDetail: String? = nil
    var waitedMs: Int? = nil
    var conversations: [String]? = nil
    var unplaced: Int? = nil
    var readMore: JSONValue? = nil
    var hasMore: Bool? = nil
    var nextOffset: Int? = nil
    var tasks: JSONValue? = nil
    var receipt: JSONValue? = nil
    var messageFacts: JSONValue? = nil
    var inspectReceipt: JSONValue? = nil
    var conversationID: String? = nil
    var threadID: String? = nil
    var appChatTitle: String? = nil
    var untrustedRemoteData: Bool? = nil
    var trusted: Bool? = nil
    var graphEntity: String? = nil
    var graphEntityUnavailable: String? = nil
}

struct AgentSent: DoorAnswer {
    struct Thread: DoorAnswer {
        let conversation: String
        let exchanges: Int
        let state: String
        var threadID: String? = nil
        var waitOn: String? = nil
    }

    var reply: String? = nil
    let delivery: String
    var detail: String? = nil
    let agent: String
    var agentID: String? = nil
    var conversation: String? = nil
    var exchange: String? = nil
    var state: String? = nil
    var replyFrom: String? = nil
    var repliedAt: String? = nil
    var deliveredAt: String? = nil
    var replyTruncated: Bool? = nil
    var completed: Bool? = nil
    var sent: Bool? = nil
    var needsInput: Bool? = nil
    var needsAuthentication: Bool? = nil
    var waitIgnored: String? = nil
    var waitDetail: String? = nil
    var queued: JSONValue? = nil
    var threadNote: String? = nil
    var readWith: JSONValue? = nil
    var replyWith: JSONValue? = nil
    var remedy: JSONValue? = nil
    var reason: String? = nil
    var error: JSONValue? = nil
    var artifacts: JSONValue? = nil
    var parts: JSONValue? = nil
    var thread: Thread? = nil
    var messageFacts: JSONValue? = nil
    var conversationID: String? = nil
    var messageID: String? = nil
    var taskID: String? = nil
    var untrustedRemoteData: Bool? = nil
    var trusted: Bool? = nil
    var evidence: String? = nil
    var live: JSONValue? = nil
    var canReply: Bool? = nil
    var canReplyDetail: String? = nil
    var inspectReceipt: JSONValue? = nil
    var threadID: String? = nil
    var appChatTitle: String? = nil
    var delivered: JSONValue? = nil
    var read: JSONValue? = nil
    var replyState: String? = nil
    var replyLocation: JSONValue? = nil
    var receiptTruncated: Bool? = nil
    var safeToResend: Bool? = nil
    var automaticResend: Bool? = nil
    var terminal: Bool? = nil
    var executionError: JSONValue? = nil
    var healed: JSONValue? = nil
    var repair: JSONValue? = nil
    var bodyItem: JSONValue? = nil
    var attribution: JSONValue? = nil
    var messages: JSONValue? = nil
    var heldAnswer: String? = nil
    var heldAnswerDelivered: Bool? = nil
    var unverifiedReply: JSONValue? = nil
    var sourceAvailability: JSONValue? = nil
    var readError: JSONValue? = nil
    var retentionError: JSONValue? = nil
    var retainedSend: JSONValue? = nil
    var backgroundSend: Bool? = nil
    var queuePosition: Int? = nil
    var sentAt: String? = nil
    var elapsedMs: Int? = nil
    var firstActivityAt: String? = nil
    var timingError: String? = nil
    var requestID: String? = nil
}

struct AgentStopped: DoorAnswer {
    let stopped: Bool
    let detail: String
    var stopState: String? = nil
    var withdrawn: Bool? = nil
    var queueCleared: Int? = nil
    var agent: String? = nil
    var agentID: String? = nil
    var conversation: String? = nil
    var state: String? = nil
    var exchange: String? = nil
    var approvalID: String? = nil
    var sent: Bool? = nil
    var exchanges: [SessionExchange]? = nil
}

struct AgentReplied: DoorAnswer {
    let agent: String
    let conversation: String
    let exchange: String
}
