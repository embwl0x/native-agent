import Foundation
import DeskCore
import NativeAgentShared
// Blueprint: | `AgentJob.swift` | Saved job commission, permissions, place and work outcome. |

public struct AgentJob: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case working
        case needsYou = "needs_you"
        case done
        case delivered
        case failed
        case stopped

        public var isTerminal: Bool { ![.working, .needsYou].contains(self) }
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

    /// The stem's verdict on `done`. `unavailable` is no verdict: the check could not run, so the job is delivered, unchecked.
    public struct Check: Codable, Sendable, Equatable {
        public enum Verdict: String, Codable, Sendable { case passed, failed, unavailable }
        public var verdict: Verdict
        public var output: String
        /// Output read from the job's own folder carries the organ's words.
        public var fromJobFolder: Bool
        public var at: Date
    }

    public struct Deliverable: Codable, Sendable, Equatable {
        public var path: String
        public var ref: String?
        public var version: Int?
        public var refusal: String?
    }

    /// The organ's prose: its labelled report, kept as data. It never instructs the agent and never latches elevation.
    public struct Report: Codable, Sendable, Equatable {
        public var text: String
        public var truncated: Bool
        /// The model the organ said it used; it is the organ's, set in its own config by the user.
        public var model: String?
        public var sources: [String]? = nil
        var whole: String? = nil
    }

    public struct Commission: Codable, Sendable, Equatable {
        public var session: String?
        public var surface: String
        /// Ingress-bound provenance for checking launch authority again after restart; absent proof cannot launch ACP.
        public var origin: SecurityOriginContext? = nil
    }

    public var id: String
    public var lifeID: String?
    public var contact: String
    public var name: String
    public var brief: String
/// The agent's own line's written self (a researcher, a critic): it stands in place of the agent's persona text. Nil is the agent itself.
    public var instructions: String?
    public var peers: [String]?
    public var elevated: [String]?
    /// The commissioning turn's file access bounds the job's envelope or own line. Nil means no turn narrowed it.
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
    /// Stopped by the agent through agent.cancel: the agent already knows, so its settle wakes nothing.
    public var stoppedByHer: Bool?
    public var restored: Bool?
    public var startedAt: Date
    public var updatedAt: Date
    public var endedAt: Date?

    public static let own = "self"
    public var isOwn: Bool { contact == Self.own }
    public var agent: String { isOwn ? Self.own : "peer:" + contact }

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
