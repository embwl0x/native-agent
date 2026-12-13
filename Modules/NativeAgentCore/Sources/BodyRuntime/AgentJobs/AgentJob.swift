import Foundation
import DeskCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentJob.swift` | Saved job commission, permissions, place and work outcome. |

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
    var returnOwed: Bool? = nil
    var receivedIn: String? = nil
    var continued: Int? = nil
    var said: String? = nil

    public static let own = "self"
    public var isOwn: Bool { contact == Self.own }
    public var agent: String { isOwn ? Self.own : "peer:" + contact }
    var returnOnce: String { "job:" + id + ":" + state.rawValue + (continued.map { ":" + String($0) } ?? "") }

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
