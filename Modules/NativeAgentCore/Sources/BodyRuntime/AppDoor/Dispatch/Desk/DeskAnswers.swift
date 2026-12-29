import Foundation
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `DeskAnswers.swift` | The Desk item every Desk action answers and takes, with its links and attempts, and the read, list, archive and receipt around it |

struct DoorRead: Codable, Sendable {
    let tool: String
    let arguments: [String: JSONValue]

    static func desk(_ handle: String) -> Self { Self(tool: "desk_read", arguments: ["handle": .string(handle)]) }
    static func message(_ id: String, session: String) -> Self {
        Self(tool: "read_chat_message", arguments: ["session_id": .string(session), "message_id": .string(id)])
    }
}

struct DoorCall: Codable, Sendable {
    struct Input: Codable, Sendable {
        let action: String?
        let args: [String: JSONValue]?
        let page: String?
        let item: String?
    }

    let tool: String
    let input: Input

    init(_ action: String, _ args: [String: JSONValue]) {
        tool = "app"
        input = Input(action: action, args: args, page: nil, item: nil)
    }

    init(page: String, item: String) {
        tool = "app"
        input = Input(action: nil, args: nil, page: page, item: item)
    }
}

struct DeskEntry: DoorThing {
    static let kind = "desk_item"
    static let identity = "handle"

    struct Progress: Codable, Sendable {
        let done: Int
        let total: Int
        let note: String?
    }

    struct Sequencing: Codable, Sendable {
        let readyInDesk: Bool
        let deferred: Bool
        let dependencyCycle: Bool
        let blockingItems: [DoorRead]
        let additionalBlockers: Bool
    }

    struct Excerpt: Codable, Sendable {
        let timestamp: String
        let excerpt: String
        let truncated: Bool

        init(_ note: DeskNote, around match: String.Index? = nil) {
            let text = note.text
            let start = match.flatMap { text.index($0, offsetBy: -100, limitedBy: text.startIndex) } ?? text.startIndex
            let words = text[start...].prefix(600)
            timestamp = note.ts
            excerpt = String(words)
            truncated = start != text.startIndex || words.endIndex != text.endIndex
        }
    }

    struct Attempt: Codable, Sendable {
        let attemptID: String
        let day: String
        let slot: String
        let reservedAt: String
        let receipt: String?
        let completedAt: String?
        let disposition: String?
        let artifactRefs: [String]?

        init(_ attempt: DeskWorkAttempt) {
            attemptID = attempt.attemptId
            day = attempt.day
            slot = attempt.slot
            reservedAt = attempt.reservedAt
            receipt = attempt.receipt.trimmedNonEmpty.map(DeskEntry.bounded)
            completedAt = attempt.completedAt.trimmedNonEmpty
            disposition = attempt.disposition?.rawValue
            artifactRefs = attempt.artifactRefs.isEmpty ? nil : DeskEntry.bounded(attempt.artifactRefs)
        }
    }

    struct HeardIn: Codable, Sendable {
        let sessionID: String
        let turnID: String
    }

    let handle: String
    let title: String
    let status: String
    let nextMove: String
    let when: String?
    let summary: String?
    let alias: String
    let project: String
    let displayStatus: String
    let isOpen: Bool
    let updatedAt: String
    let place: String
    let blockedReason: String?
    let waitingOn: String?
    let deferUntil: String?
    let comesBack: String?
    let intention: QueueEntry?
    let recordedProgress: Progress?
    let heldBy: String?
    let sequencing: Sequencing?
    let readLocator: DoorRead?
    let parentRead: DoorRead?
    let replyDeliveries: [String]
    var matchingNote: Excerpt?
    var latestRecordedNotes: [Excerpt]?
    let noteCount: Int?
    let referenceCount: Int?
    let childCount: Int?
    let lastRecordedAttempt: Attempt?
    let lastRecordedWorkSession: Attempt?
    var stepRef: String?
    var heardIn: HeardIn?
    var storedStatus: String?
    var blockedOn: [String]?
    var messageStanding: String?

    init(_ item: DeskItem, state: DeskState, plans: DeskSequencing.Plan, dataRoot: URL, peerName: (String) -> String?,
         listed: Bool, showingNotes: Bool = false) {
        let plan = plans.byHandle[item.handle]
        let move = DeskNextMove(item, in: state, plan: plan, dataRoot: dataRoot), entry = MyQueue.entry(item)
        handle = item.handle
        title = String(item.displayTitle(dataRoot: dataRoot, peerName: peerName).prefix(300))
        status = item.statusDescription
        let rest = OwnWork.rest(item)
        nextMove = rest == nil ? move.who : "event"
        when = entry == nil && !item.status.isTerminal ? Self.bounded(rest ?? move.condition) : nil
        summary = item.summary.map(Self.bounded)
        alias = item.alias
        project = String(item.project.prefix(200))
        displayStatus = AgentScreen.deskState(item)
        isOpen = !item.status.isTerminal
        updatedAt = item.updatedAt
        place = item.project == MyQueue.project && item.step != nil ? "MY QUEUE" : "board"
        blockedReason = item.blockedReason.map(Self.bounded)
        waitingOn = item.waitingOn.map(Self.bounded)
        if !listed { messageStanding = DeskWaitReading.waitingForReply(item, dataRoot: dataRoot).map(Self.bounded) }
        deferUntil = item.deferUntil
        let handoff = DeskWaitReading.handoff(dataRoot)
        let reason = item.waitsOnParty ? nil : item.step?.causalWait?.sourceTime?.reason()
        comesBack = entry == nil && !item.status.isTerminal ? rest ?? reason ?? move.comesBack(handoff: handoff).map(Self.bounded) : nil
        intention = entry.map { QueueEntry($0, in: state, plan: plan, move: move, dataRoot: dataRoot, resting: rest, handoff: handoff) }
        recordedProgress = item.progress.map { Progress(done: $0.done, total: $0.total, note: $0.note.map(Self.bounded)) }
        heldBy = plan?.heldBy.map { parent in state.items.first { $0.handle == parent }.map { "desk." + $0.alias } ?? parent }
        sequencing = plan.map {
            Sequencing(readyInDesk: $0.isReady, deferred: $0.isDeferred, dependencyCycle: $0.blockedByCycle,
                blockingItems: $0.effectiveBlockers.prefix(5).map(DoorRead.desk), additionalBlockers: $0.effectiveBlockers.count > 5)
        }
        readLocator = listed ? .desk(item.handle) : nil
        parentRead = item.parent.map(DoorRead.desk)
        replyDeliveries = item.refs.compactMap {
            guard case .trace(let id, let kind) = $0.kind, kind == "reply_delivery" else { return nil }
            return id
        }
        noteCount = listed ? item.notes.count : nil
        referenceCount = listed ? item.refs.count : nil
        childCount = listed ? (plans.children[item.handle]?.count ?? 0) : nil
        latestRecordedNotes = showingNotes ? item.notes.suffix(3).map { Excerpt($0) } : nil
        lastRecordedAttempt = item.workAttempts.last { $0.lane == .ownerCadence }.map { Attempt($0) }
        lastRecordedWorkSession = item.workAttempts.last { $0.lane == .pursuit }.map { Attempt($0) }
    }

    static func bounded(_ text: String) -> String {
        text.count > 800 ? String(text.prefix(800)) + " … [truncated; desk.read with detail_offset 0 reads the record whole]" : text
    }

    static func bounded(_ texts: [String]) -> [String] {
        texts.prefix(8).map(bounded)
            + (texts.count > 8 ? ["[\(texts.count - 8) more entries; desk.read with detail_offset 0 reads the record whole]"] : [])
    }

    static func bounded(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text): .string(bounded(text))
        case .array(let values):
            .array(values.prefix(8).map { bounded($0) }
                + (values.count > 8 ? [.string("[\(values.count - 8) more entries; desk.read with detail_offset 0 reads the record whole]")] : []))
        case .object(let fields): .object(fields.mapValues(bounded))
        default: value
        }
    }
}

struct DeskLink: DoorAnswer {
    let kind: String
    let refID: String
    var title: String?
    var label: String?
    var url: String?
    var path: String?
    var line: Int?
    var repo: String?
    var number: Int?
    var sha: String?
    var status: String?
    var checks: String?
    var name: String?
    var handoffID: String?
    var sessionID: String?
    var id: String?
    var traceKind: String?
    var text: String?
    var step: JSONValue?

    init(_ ref: DeskRef, whole: Bool = false) {
        func told(_ text: String?) -> String? { whole ? text : text.map(DeskEntry.bounded) }
        kind = ref.kind.token
        refID = ref.refId
        switch ref.kind {
        case .file(let path, let line, let label): (self.path, self.line, self.label) = (told(path), line, told(label))
        case .commit(let sha, let repo, let label, let status):
            (self.sha, self.repo, self.label, self.status) = (told(sha), told(repo), told(label), told(status))
        case .ghIssue(let repo, let number, let title, let status):
            (self.repo, self.number, self.title, self.status) = (told(repo), number, told(title), told(status))
        case .ghPr(let repo, let number, let title, let status, let checks):
            (self.repo, self.number, self.title, self.status, self.checks) = (told(repo), number, told(title), told(status), told(checks))
        case .url(let url, let title): (self.url, self.title) = (told(url), told(title))
        case .agent(let name, let handoff, let session): (self.name, handoffID, sessionID) = (told(name), told(handoff), told(session))
        case .approval(let id, let status): (self.id, self.status) = (told(id), told(status))
        case .trace(let id, let kind): (self.id, traceKind) = (told(id), told(kind))
        case .note(let text): self.text = told(text)
        case .step:
            var saved = ref.toJSON().objectValue ?? [:]
            saved["kind"] = nil
            saved["refId"] = nil
            saved["room"] = nil
            saved["needSources"] = nil
            saved["needSourceIssue"] = nil
            saved["ownWork"] = nil
            saved["actionRequested"] = nil
            saved["sayRequested"] = nil
            if !whole {
                saved["needs"] = nil
                saved["sourceTime"] = nil
                if var cause = saved["causalWait"]?.objectValue {
                    cause["sourceTime"] = nil
                    cause["sources"] = nil
                    cause["baselines"] = nil
                    saved["causalWait"] = .object(cause)
                }
            }
            step = whole ? .object(saved) : DeskEntry.bounded(.object(saved))
        }
    }
}

struct DeskNoteEntry: DoorAnswer {
    let timestamp: String
    let text: String
    let author: String?
    let truncated: Bool
    var repeats: Int? = nil
    var repeatsSince: String? = nil
}

struct DeskReading: DoorAnswer {
    struct Laid: Codable, Sendable {
        let makeRef: String
        let title: String?
        let read: String
        let newVersion: String
    }

    struct Card: Codable, Sendable {
        let id: String
        let title: String
        let summary: String
        let detail: String?
        let status: String
        let source: String
        let createdAt: String
        let actions: [String]
        let nextCall: DoorCall
        let note: String
    }

    struct Archived: DoorAnswer {
        let handle: String
        let title: String
        let project: String
        let summary: String
        let status: String
        let closedAt: String
    }

    struct Archives: Codable, Sendable {
        let items: [Archived]
        let total: Int
        let count: Int
        let limit: Int?
        let offset: Int
        let hasMore: Bool
        let issue: String?
    }

    struct Table: Codable, Sendable {
        let ref: String
        let title: String
    }

    var items: [DeskEntry]?
    var record: DeskEntry?
    var notes: [DeskNoteEntry]?
    var linkedEvidence: [DeskLink]?
    var children: [DeskEntry]?
    var onTheTable: [Laid]?
    var total: Int?
    var count: Int?
    var hasMore: Bool?
    var nextRead: DoorRead?
    var offset: Int?
    var limit: Int?
    var matchedCount: Int?
    var noteCount: Int?
    var notesOffset: Int?
    var notesHasMore: Bool?
    var nextNotes: DoorRead?
    var linkedEvidenceCount: Int?
    var linksHasMore: Bool?
    var nextLinks: DoorRead?
    var wholeRecord: String?
    var earlierSteps: String?
    var detailText: String?
    var detailOffset: Int?
    var detailVersion: String?
    var hasMoreDetails: Bool?
    var nextDetailOffset: Int?
    var archives: Archives?
    var archivesTotal: Int?
    var archivesHasMore: Bool?
    var nextArchiveRead: DoorCall?
    var card: Card?
    var liveItemCount: Int?
    var topLevelItemCount: Int?
    var openIntentionCount: Int?
    var boardCounts: String?
    var countScope: String?
    var waitingOnUserRead: String?
    var lastChange: String?
    var table: Table?
    var detail: String?
    var meaning: String?
}

struct QueueList: DoorAnswer {
    var room: String?
    let items: [QueueEntry]
    let total: Int
    let count: Int
    let hasMore: Bool
    let nextRead: DoorRead?
    let offset: Int
    let limit: Int?
    let meaning: String
    var archives: DeskReading.Archives?
    var archivesTotal: Int?
    var archivesHasMore: Bool?
    var nextArchiveRead: DoorCall?
    var waitingOnUserRead: String?
}

struct QueueReceipt: DoorAnswer {
    struct Pursuit: Codable, Sendable {
        let id: String
        let handle: String
        let title: String
    }

    struct Steering: Codable, Sendable {
        let sources: [String]
        let elevated: [String]
    }

    var id: String?
    var confirmation: String?
    var room: String?
    let queue: String
    var nextMove: String?
    var when: String?
    var next: [String]?
    var until: String?
    var habit: JSONValue?
    var say: String?
    var atItsMoment: String?
    var waitFor: JSONValue?
    var aim: DeskAim?
    var best: JSONValue?
    var timing: String?
    var handle: String?
    var pursuit: Pursuit?
    var cardFollowUp: String?
    var makeMarkFailure: String?
    var outcomeSummary: String?
    var completedAt: String?
    var linkedReturnsUnjudged: String?
    var checkpointReleased: Bool?
    var fileWatches: [JSONValue]?
    var peerSteering: Steering?
    var notes: [DeskNoteEntry]?
    var linkedEvidence: [DeskLink]?
    var decisions: [String]?
    var artifacts: [String]?
}

struct DeskReceipt: DoorAnswer {
    let handle: String
    var alias: String?
    var project: String?
    var noteAt: String?
    var confirmation: String?
    var nextMove: String?
    var when: String?
    var waitFor: JSONValue?
    var already: String?
    var closed: Int?
    var handles: [String]?
    var note: String?
    var judgmentGap: String?
}

struct DeskAdded: DoorAnswer {
    let handle: String
    let alias: String
    let disposition: String
    let created: Bool
    let nextMove: String
    let when: String
    let deferUntil: String?
    let confirmation: String
    let noteAt: String?
}

struct DeskNagAnswer: DoorAnswer {
    struct Scope: Codable, Sendable {
        let kind: String
        let id: String
        let enabled: Bool
    }

    struct Config: Codable, Sendable {
        let enabled: Bool
        let windowID: Int
        let mutedUntil: String?
        let scopes: [Scope]
        let nagged: [String: Int]

        init(_ config: DeskNagConfig) {
            enabled = config.enabled
            windowID = config.windowId
            mutedUntil = config.mutedUntil.trimmedNonEmpty
            scopes = config.scopes.map { Scope(kind: $0.kind.rawValue, id: $0.id, enabled: $0.enabled) }
            nagged = config.ledger
        }
    }

    var confirmation: String?
    var summary: String?
    var config: Config?
    var handle: String?
    var drift: [String]?
    var proposal: DeskNotificationProposal?
    var lastChange: String?
    var evaluatedAt: Double?
}
