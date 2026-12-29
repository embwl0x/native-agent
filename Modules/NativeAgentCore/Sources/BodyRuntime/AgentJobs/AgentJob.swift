import Foundation
import DeskCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob.swift` | Saved commission, the one attempt it stands on, the ending it follows, Codex pickup evidence, shared progress and the identity of each request or ending. |

public struct AgentJob: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case working
        case needsYou = "needs_you"
        case done
        case delivered
        case failed
        case stopped

        public var isTerminal: Bool {
            switch self {
            case .working, .needsYou: false
            case .done, .delivered, .failed, .stopped: true
            }
        }
    }

    public struct Place: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case folder, repo }
        public var kind: Kind
        public var path: String
    }

    public struct Envelope: Codable, Sendable, Equatable {
        public var writes: Bool
        public var network: Bool
        public var folder: String?
    }

    public struct Done: Codable, Sendable, Equatable {
        public var command: String?
        public var file: String?
        public var grep: String?
        public var inFile: String?

        enum CodingKeys: String, CodingKey { case command, file, grep, inFile = "in" }
    }

    public struct Check: Codable, Sendable, Equatable {
        public enum Verdict: String, Codable, Sendable { case passed, failed, unavailable, unchanged, unfinished = "did_not_finish", cutOff = "cut_off" }
        public var verdict: Verdict
        public var output: String
        public var fromJobFolder: Bool
        public var at: Date
    }

    public struct Deliverable: Codable, Sendable, Equatable {
        public var path: String
        public var ref: String?
        public var version: Int?
        public var refusal: String?
    }

    public struct Report: Codable, Sendable, Equatable {
        public var text: String
        public var truncated: Bool
        public var model: String?
        public var sources: [String]? = nil
        var whole: String? = nil
        public var value: JSONValue? = nil
        public var valueError: String? = nil
        var valueInReport: Bool? = nil
        var partial: Bool? = nil
    }

    public struct Helper: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
        var version: Int? = nil
    }

    public struct Birth: Codable, Sendable, Equatable {
        public var session: String
        public var boundary: String
        public var withheld: [String]
    }

    public struct Commission: Codable, Sendable, Equatable {
        public var session: String?
        public var surface: String
        public var origin: SecurityOriginContext? = nil
        public var turn: String? = nil
        var ownWork: Bool? = nil
        var reply: String? = nil
    }

    enum RelayDelivery: String, Codable, Sendable { case delivered, held, refused }

    enum Send: Codable, Sendable, Equatable {
        case codex(thread: String)
        case claude(session: String, boundary: ClaudeSessions.Sources.TranscriptBoundary?)

        var session: String {
            switch self {
            case .codex(let thread): thread
            case .claude(let session, _): session
            }
        }
    }

    public var id: String
    public var lifeID: String?
    public var contact: String
    public var name: String
    public var brief: String
    public var instructions: String?
    public var helper: Helper?
    public var choice: ProviderTurnChoice?
    public var from: Birth?
    public var result: JSONValue?
    public var peers: [String]?
    public var elevated: [String]?
    public var fileAccess: ICloudChatFileAccessPolicy.Ceiling?
    public var place: Place?
    public var worktree: Worktree?
    public var envelope: Envelope
    public var done: Done?
    public var desk: String?
    public var state: State
    public var session: String?
    public var note: String?
    public var request: JobPermissionRequest?
    public var deliverables: [Deliverable]
    public var report: Report?
    public var check: Check?
    public var detail: String?
    public var commission: Commission
    public var restored: Bool?
    public var startedAt: Date
    public var updatedAt: Date
    public var endedAt: Date?
    var judgments: [Judgment]? = nil
    var returnOwed: Bool? = nil
    var returnTold: Bool? = nil
    var receivedIn: String? = nil
    var continued: Int? = nil
    var earlier: [Earlier]? = nil
    var said: String? = nil
    var codexThread: String? = nil
    var send: Send? = nil
    var relayDelivery: RelayDelivery? = nil
    var codexQueue: CodexQueue? = nil
    var codexStopUnconfirmed: Bool? = nil
    var follows: Follows? = nil
    var attempt: Attempt? = nil
    var theirs: [Words]? = nil
    var left: Left? = nil
    var checking: Checking? = nil
    var retaken: Int? = nil
    var destination: Projects.Destination? = nil
    var checkout: String? = nil

    struct Follows: Codable, Sendable, Equatable {
        let job: String
        let ending: String
        let session: String?
        let steering: [String]
        var attempt: String? = nil
        var turn: String? = nil
    }

    struct CodexQueue: Codable, Sendable, Equatable {
        enum Review: String, Codable, Sendable { case pending, unconfirmed }
        let id: String
        var fileOnly: Bool
        let pickupBy: Date?
        var review: Review?

        var advice: String {
            fileOnly ? "Waiting for Codex to start. Opening that thread may be needed." : "Waiting for Codex to start."
        }
    }

    enum Wait: String, Sendable {
        case queued, unconfirmed, stopUnconfirmed = "stop_unconfirmed"

        var label: String {
            switch self {
            case .queued: "queued, not yet started"
            case .unconfirmed: "pickup unconfirmed"
            case .stopUnconfirmed: "stop unconfirmed"
            }
        }
    }

    var codexWait: Wait? {
        guard state == .working, case .codex? = send else { return nil }
        if codexTurn != nil { return codexStopUnconfirmed == true ? .stopUnconfirmed : nil }
        guard attempt?.sight == nil, let codexQueue, codexQueue.review != .unconfirmed else { return .unconfirmed }
        return .queued
    }

    var pickupOverdue: Bool { codexWait == .queued && codexQueue?.review == .pending }
    var awaitingArrival: Bool { state == .working && send != nil && messageStanding?.heard == false }
    var progressState: String {
        if awaitingArrival { return codexWait?.rawValue ?? (relayDelivery == .held ? "held" : "unconfirmed") }
        return following == nil ? codexWait?.rawValue ?? (isChecking ? "checking" : state.rawValue) : state.rawValue
    }
    var moving: Bool { state == .working && !awaitingArrival && codexWait == nil && following == nil }
    var progressNote: String? {
        if let following { return following }
        if awaitingArrival, codexWait == nil { return messageWord }
        return switch codexWait {
        case .queued: codexQueue.map { (pickupOverdue ? "Still queued at the pickup check. " : "") + $0.advice }
        case .unconfirmed: messageWord + ". Nothing was resent."
        case .stopUnconfirmed: "Codex shows an interruption without a confirmed stop. Still watching."
        case nil: checking.map { "Checking its work since \(NativeTimestampFormat.local($0.startedAt)): " + $0.what } ?? note
        }
    }

    var dispatchEvidence: String? {
        guard send != nil else { return nil }
        return messageWord
    }

    var holdsFiles: Bool { worktree.map { $0.applied == nil && $0.discarded != true } ?? false }

    public static let own = "self"
    public var isOwn: Bool { contact == Self.own }
    public var agent: String { isOwn ? Self.own : "peer:" + contact }
    var readWith: ActionCall { ActionCall(action: "agent.read", args: ["agent": .string(agent), "job": .string(id)]) }
    var currentBrief: String { said ?? brief }
    var asks: JobPermissionRequest.Asks? {
        guard state == .needsYou, let request else { return nil }
        if let asks = request.asks { return asks }
        if send != nil { return .elsewhere }
        if request.id.hasPrefix("ask-") || request.title.hasPrefix(name + " asks for access: ") { return .user }
        return request.title.hasPrefix(name + " asks for more input: ") ? .agent : nil
    }

    static func returnedEnding(_ news: Happening, of id: String) -> State? {
        let subject = "job:" + id
        guard news.kind == .returned, news.subject == subject, news.door == subject, news.once.hasPrefix(subject + ":"),
              let raw = news.once.dropFirst(subject.count + 1).split(separator: ":", maxSplits: 1).first,
              let state = State(rawValue: String(raw)), state.isTerminal else { return nil }
        return state
    }

    var returnOnce: String {
        let key = "job:" + id + ":" + state.rawValue
        if state == .working, let attempt, attempt.sight != nil { return key + ":sight:" + (transcriptRelay ?? attempt.id) }
        if turnSaid, let attempt, let said = attempt.background?.told { return key + ":turn:" + attempt.id + ":" + said }
        if pickupOverdue { return key + ":pickup" }
        if state == .needsYou, let request { return key + ":" + request.id }
        return key + (continued.map { ":" + String($0) } ?? "") + (retaken.map { ":again" + String($0) } ?? "")
    }

    var provenance: AgentJobProvenance {
        .init(contact: name, peerID: isOwn ? nil : contact, job: id, brief: brief, since: startedAt, held: Set(deliverables.compactMap(\.ref)))
    }

    var steering: [String] { Array(Set((peers ?? []) + (elevated ?? []) + (report?.sources ?? []))).sorted() }

    var reportSources: [String] {
        guard let report, !report.text.isEmpty else { return [] }
        return isOwn ? steering : [agent]
    }
    public var kind: String { place?.kind.rawValue ?? "none" }

    static func shortName(_ id: String) -> String { String(id.prefix(12)) }

    public static func isID(_ text: String) -> Bool {
        text.hasPrefix("job-") && UUID(uuidString: String(text.dropFirst(4))) != nil
    }
}
