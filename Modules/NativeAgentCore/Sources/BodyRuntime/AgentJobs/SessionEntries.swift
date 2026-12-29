import PersistenceCore
// Blueprint: | `SessionEntries.swift` | The Codex thread and the Claude Code session every session action answers and takes, their lists, and the stop of a Codex turn |

struct CodexThread: DoorThing {
    static let kind = "codex_thread"
    static let identity = "thread"

    let thread: String
    let title: String?
    let folder: String?
    let standing: String
    let lastMoved: String?
    let model: String?
    let began: String?
    var question: String? = nil
    var activeJob: String? = nil
    var lastAsked: String? = nil
    var lastAskedAt: String? = nil
    var lastAskedUnavailable: Bool? = nil
    var latest: String? = nil
    var through: String? = nil
    var earlierAsk: SessionExchange? = nil
    var exchanges: [SessionExchange]? = nil
    var clipped: Bool? = nil
    var nextCursor: String? = nil
    var archived: Bool? = nil
    struct Pickup: Codable, Sendable {
        let job: String
        let clientID: String
        let state: String
    }
    var pickup: [Pickup]? = nil
    var delivery: String? = nil
    var queuedID: String? = nil
    var checkedTurns: Int? = nil
    var detail: String? = nil
    var nextCall: DoorCall? = nil
    var clientID: String? = nil
    var readWith: ActionCall? = nil
    var cleanupIssue: String? = nil
    var agent: String? = nil
    var untrustedRemoteData: Bool? = nil

    init(_ id: String, _ head: SessionStory.Head) {
        thread = id
        (title, folder, model) = head.words
        (standing, began, lastMoved) = (head.standing.rawValue, head.began, head.moved)
    }
}

struct CodexThreads: DoorAnswer {
    struct Picked: Codable, Sendable {
        let thread: String
        let why: String
    }

    let sessions: [CodexThread]
    let nextCursor: String?
    let archived: Bool
    var picked: Picked? = nil
    var story: CodexThread? = nil
    var storyUnavailable: String? = nil
    var cleanupIssue: String? = nil
    var agent: String? = nil
    var untrustedRemoteData: Bool? = nil
}

struct CodexStopped: DoorAnswer {
    let thread: String
    let stopped: Bool
    var turn: String? = nil
    var queuedID: String? = nil
    var clientID: String? = nil
    var readWith: ActionCall? = nil
    var cleanupIssue: String? = nil
    var agent: String? = nil
    var untrustedRemoteData: Bool? = nil
}

struct ClaudeSession: DoorThing {
    static let kind = "claude_session"
    static let identity = "session"

    let session: String
    let title: String?
    let folder: String?
    let standing: String
    let lastMoved: String?
    let model: String?
    let began: String?
    var name: String? = nil
    var reachable: Bool? = nil
    var question: String? = nil
    var waitingFor: String? = nil
    var needsAction: String? = nil
    var standingSince: String? = nil
    var lastAsked: String? = nil
    var lastAskedAt: String? = nil
    var lastAskedUnavailable: Bool? = nil
    var latest: String? = nil
    var through: String? = nil
    var earlierAsk: SessionExchange? = nil
    var exchanges: [SessionExchange]? = nil
    var clipped: Bool? = nil
    var nextCursor: String? = nil
    var archived: Bool? = nil
    var skippedRows: Int? = nil
    var afterFound: Bool? = nil
    var answered: Bool? = nil
    var messageFacts: JSONValue?
    var detail: String? = nil
    var unavailableRelayEvidence: Int? = nil
    var standingUnavailable: String? = nil
    var jobsUnavailable: Bool? = nil
    var unavailableIndexFolders: Int? = nil
    var agent: String? = nil
    var untrustedRemoteData: Bool? = nil

    init(_ id: String, _ head: SessionStory.Head) {
        session = id
        (title, folder, model) = head.words
        (standing, began, lastMoved) = (head.standing.rawValue, head.began, head.moved)
    }
}

struct ClaudeSessionList: DoorAnswer {
    struct Picked: Codable, Sendable {
        let session: String
        let why: String
    }

    let sessions: [ClaudeSession]
    let nextCursor: String?
    let archived: Bool
    var skippedLiveRows: Int? = nil
    var skippedIndexFiles: [String]? = nil
    var unavailableIndexFolders: Int? = nil
    var jobsUnavailable: Bool? = nil
    var picked: Picked? = nil
    var story: ClaudeSession? = nil
    var storyUnavailable: String? = nil
    var agent: String? = nil
    var untrustedRemoteData: Bool? = nil
}
