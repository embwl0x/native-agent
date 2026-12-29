import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `JobEntry.swift` | The commission every job action answers and takes: where it stands, what it gave, what may be done with it now, and the awaited lines around it |

struct ActionCall: Codable, Sendable {
    let action: String
    let args: [String: JSONValue]
}

struct JobEntry: DoorThing {
    static let kind = "job"
    static let identity = "job"

    struct Words: Codable, Sendable {
        let by: String
        let text: String
        let untrustedRemoteData: Bool
    }

    struct AskedIn: Codable, Sendable {
        let sessionID: String
        var name: String? = nil
        var nameUnavailable: String? = nil
    }

    struct Judged: Codable, Sendable {
        let ending: String
        let choice: String
        let at: String
        let evidence: String
        let basis: String
    }

    struct As: Codable, Sendable {
        let helper: String
        let name: String
    }

    struct RanAs: Codable, Sendable {
        let name: String
        let assignmentVersion: Int?
        let model: String?
        let notebook: String
        let words: String
    }

    struct Mind: Codable, Sendable {
        let provider: String
        let model: String
        let reasoningEffort: String
    }

    struct From: Codable, Sendable {
        let sessionID: String
        let through: String
    }

    struct Place: Codable, Sendable {
        let kind: String
        let path: String
    }

    struct Piece: Codable, Sendable {
        let ref: String
        let version: Int?
        let madeBy: String?
    }

    struct Patch: Codable, Sendable {
        let bytes: Int?
        var piece: Piece? = nil
        var notRegistered: String? = nil
        var path: String? = nil
    }

    struct Diff: Codable, Sendable {
        let worktree: String
        let branch: String
        let base: String
        let repo: String?
        let head: String?
        var fileCount: Int? = nil
        var files: [String]? = nil
        var captured: String? = nil
        var patch: Patch? = nil
        let applied: String?
        let discarded: Bool?
        var applyWith: ActionCall? = nil
        var discardWith: ActionCall? = nil
    }

    struct Needs: Codable, Sendable {
        var id: String? = nil
        let title: String
        var subject: String? = nil
        var from: String? = nil
        var how: String? = nil
        var card: String? = nil
        var untrustedRemoteData: Bool? = nil
        var answered: String? = nil
    }

    struct Deliverable: Codable, Sendable {
        let path: String
        let piece: Piece?
        let notRegistered: String?
    }

    struct Report: DoorAnswer {
        var by: String
        var text: String
        let model: String?
        var helper: String?
        var detail: String? = nil
        var truncated: Bool
        let partial: Bool?
        var untrustedRemoteData: Bool
        var steeredBy: [String]? = nil
        var excerpt: String? = nil
        var exitCode: Int? = nil
        var readWith: ActionCall? = nil
        var thread: String?
        var turn: String?
        var outcome: String?
    }

    struct Check: Codable, Sendable {
        let verdict: String
        var output: String? = nil
        var at: String? = nil
        var untrustedRemoteData: Bool? = nil
    }

    struct StopSent: Codable, Sendable {
        let at: String
        let answer: Words?
    }

    struct LostSight: Codable, Sendable {
        let why: String
        let lastSeen: String?
    }

    struct Checking: Codable, Sendable {
        let what: String
        let startedAt: String
    }

    struct Left: Codable, Sendable {
        let files: [String]
        let fileCount: Int
        let at: String
        let gap: String?
    }

    struct Previous: Codable, Sendable {
        let job: String
        let attempt: String?
        let ending: String
        let standing: String
        let brief: String
        let report: Report?
        let check: Check?
        let judgment: String?
        let basis: String?
        var turn: String?
        var commissionedBy: String?
        var spent: Spent?
    }

    struct Spent: Codable, Sendable {
        var elapsedSeconds: Int? = nil
        var unknown: Bool? = nil
        var modelCalls: Int? = nil
        var inputTokens: Int? = nil
        var outputTokens: Int? = nil
        var cachedInputTokens: Int? = nil
        var cacheCreationInputTokens: Int? = nil
        var readWith: ActionCall? = nil
        var callsUnavailable: String? = nil
    }

    struct Choice: Codable, Sendable {
        let act: String
        let means: String
        let with: String
    }

    let job: String
    let state: String
    let standing: String
    var agent: String? = nil
    var name: String? = nil
    var brief: String? = nil
    var kind: String? = nil
    var startedAt: String? = nil
    var endedAt: String? = nil
    var attempt: String? = nil
    var ending: String? = nil
    var judgment: String? = nil
    var detail: String? = nil
    var agentDetail: Words? = nil
    var why: String? = nil
    var needs: Needs? = nil
    var progress: String? = nil
    var workingNote: String? = nil
    var agentNote: Words? = nil
    var background: [Report]? = nil
    var helpers: String?
    var report: Report? = nil
    var value: JSONValue? = nil
    var valueInReport: String? = nil
    var valueError: String? = nil
    var deliverables: [Deliverable]? = nil
    var check: Check? = nil
    var checking: Checking? = nil
    var diff: Diff? = nil
    var destination: Projects.Destination?
    var changed: SessionExchange.Changed?
    var checkout: String?
    var landing: Projects.Landing?
    var uncertain: [String]? = nil
    var outcome: String? = nil
    var lostSight: LostSight? = nil
    var leftInFolder: Left? = nil
    var stop: String? = nil
    var stopSent: StopSent? = nil
    var stopped: Bool? = nil
    var lookedAgain: String? = nil
    var whole: Bool? = nil
    var sessionID: String? = nil
    var askedIn: AskedIn? = nil
    var steeredBy: [String]? = nil
    var steeredByTrusted: [String]? = nil
    var reach: String? = nil
    var `as`: As? = nil
    var ranAs: RanAs? = nil
    var helperSince: String? = nil
    var instructions: String? = nil
    var model: Mind? = nil
    var from: From? = nil
    var answerShape: JSONValue? = nil
    var continued: Int? = nil
    var said: String? = nil
    var wordsSent: String? = nil
    var thread: String? = nil
    var clientID: String? = nil
    var queuedID: String? = nil
    var pickupBy: String? = nil
    var session: String? = nil
    var relay: String? = nil
    var msgID: String? = nil
    var relayDelivery: String? = nil
    var messageFacts: JSONValue?
    var deliveredAt: String?
    var reportedVia: String? = nil
    var transcript: String? = nil
    var otherReport: Report? = nil
    var after: String? = nil
    var codexThread: String? = nil
    var codexTurn: String? = nil
    var envelope: AgentJob.Envelope? = nil
    var `where`: Place? = nil
    var done: AgentJob.Done? = nil
    var desk: String? = nil
    var judgments: [Judged]? = nil
    var previous: [Previous]? = nil
    var shared: [String: Spent]? = nil
    var sharedGap: String? = nil
    var continues: String? = nil
    var cameAlong: String? = nil
    var judgmentGap: String? = nil
    var recordGap: String? = nil
    var returnWatch: String? = nil
    var delivery: String? = nil
    var cleanupIssue: String? = nil
    var untrustedRemoteData: Bool? = nil
    var turn: String? = nil
    var spent: Spent? = nil
    var readWith: ActionCall? = nil
    var awaitWith: ActionCall? = nil
    var continueWith: ActionCall? = nil
    var stopWith: ActionCall? = nil
    var withdrawWith: ActionCall? = nil
    var interruptWith: ActionCall? = nil
    var acceptWith: ActionCall? = nil
    var releaseWith: ActionCall? = nil
    var lookAgainWith: ActionCall? = nil
    var checkAgainWith: ActionCall? = nil
    var choices: [Choice]? = nil

    init(_ row: AgentJob, state: String? = nil) {
        job = row.id
        self.state = state ?? row.state.rawValue
        standing = row.label
        deliveredAt = row.attempt?.arrivedAt.map { NativeTimestampFormat.fractionalZulu($0) }
    }

    init(named row: AgentJob, state: String? = nil) {
        self.init(row, state: state)
        agent = row.agent
        name = row.name
    }

    mutating func offer(_ acts: [AgentJob.Act]) {
        for act in acts {
            switch act.kind {
            case .stop: stopWith = act.call
            case .withdraw: withdrawWith = act.call
            case .interrupt: interruptWith = act.call
            case .accept: acceptWith = act.call
            case .release: releaseWith = act.call
            case .look: lookAgainWith = act.call
            case .check: checkAgainWith = act.call
            }
        }
        if !acts.isEmpty { choices = acts.map { .init(act: $0.label, means: $0.means, with: $0.field) } }
    }
}

struct JobsAwaited: DoorAnswer {
    var ended: [JobEntry] = []
    var waiting: [JobEntry]? = nil
    var working: [JobEntry]? = nil
    var unavailable: [JobEntry]? = nil
    var awaitWith: ActionCall? = nil
    var waitDetail: String? = nil
}

struct JobRuling: DoorAnswer {
    let job: String
    let ending: String
    let judgment: String
    var detail: String? = nil
}

struct JobMerge: DoorAnswer {
    let job: String
    var branch: String? = nil
    var into: String? = nil
    var commit: String? = nil
    var fileCount: Int? = nil
    let detail: String
    var recordingFailure: String? = nil
    var git: JSONValue? = nil
}

struct JobDiscard: DoorAnswer {
    let job: String
    let detail: String
}
