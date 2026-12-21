import Foundation
import DeskCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob.swift` | Saved commission, Codex pickup evidence, shared progress and the identity of each request or ending. |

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
        public enum Verdict: String, Codable, Sendable { case passed, failed, unavailable, unchanged }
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
    }

    public struct Helper: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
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
    }

    enum RelayDelivery: String, Codable, Sendable { case delivered, held }

    enum Send: Codable, Sendable, Equatable {
        case codex(thread: String, clientID: String)
        case claude(session: String, relay: String, messageID: String?, boundary: ClaudeSessions.Sources.TranscriptBoundary?)

        var session: String {
            switch self {
            case .codex(let thread, _): thread
            case .claude(let session, _, _, _): session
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
    public var stoppedByHer: Bool?
    public var restored: Bool?
    public var startedAt: Date
    public var updatedAt: Date
    public var endedAt: Date?
    var judgments: [Judgment]? = nil
    var returnOwed: Bool? = nil
    var receivedIn: String? = nil
    var continued: Int? = nil
    var said: String? = nil
    var codexThread: String? = nil
    var codexTurn: String? = nil
    var send: Send? = nil
    var relayDelivery: RelayDelivery? = nil
    var codexQueue: CodexQueue? = nil
    var codexStopUnconfirmed: Bool? = nil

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
        guard let codexQueue, codexQueue.review != .unconfirmed else { return .unconfirmed }
        return .queued
    }

    var pickupOverdue: Bool { codexWait == .queued && codexQueue?.review == .pending }
    var progressState: String { codexWait?.rawValue ?? state.rawValue }
    var moving: Bool { state == .working && codexWait == nil }
    var progressNote: String? {
        switch codexWait {
        case .queued: codexQueue.map { (pickupOverdue ? "Still queued at the pickup check. " : "") + $0.advice }
        case .unconfirmed: "Pickup has not been confirmed. Do not resend."
        case .stopUnconfirmed: "Codex shows an interruption without a confirmed stop. Still watching."
        case nil: note
        }
    }

    var dispatchEvidence: String? {
        switch send {
        case .claude:
            switch relayDelivery {
            case .delivered: "Relay confirmed delivery"
            case .held: "Relay initially held the message"
            case nil: nil
            }
        case .codex: codexTurn == nil ? nil : "Matched a Codex turn"
        case nil: nil
        }
    }

    public static let own = "self"
    public var isOwn: Bool { contact == Self.own }
    public var agent: String { isOwn ? Self.own : "peer:" + contact }
    var readWith: JSONValue {
        .object(["action": .string("agent.read"), "args": .object(["agent": .string(agent), "job": .string(id)])])
    }
    var currentBrief: String { said ?? brief }
    var returnOnce: String {
        let key = "job:" + id + ":" + state.rawValue
        if pickupOverdue { return key + ":pickup" }
        if send != nil, state == .needsYou, let request { return key + ":" + request.id }
        return key + (continued.map { ":" + String($0) } ?? "")
    }

    var provenance: AgentJobProvenance {
        .init(contact: name, peerID: isOwn ? nil : contact, job: id, brief: brief)
    }

    var reportSources: [String] {
        guard let report, !report.text.isEmpty else { return [] }
        if !isOwn { return [agent] }
        return Array(Set((peers ?? []) + (elevated ?? []) + (report.sources ?? []))).sorted()
    }
    public var kind: String { place?.kind.rawValue ?? "none" }

    public static func isID(_ text: String) -> Bool {
        text.hasPrefix("job-") && UUID(uuidString: String(text.dropFirst(4))) != nil
    }
}
