import Foundation
// Blueprint: | `JobRunner.swift` | Job runner contract: one start for a new or an earlier attempt, the run it returns and how that is halted, events, deliverables, outcomes and refusal. |

public struct JobStart: Sendable {
    public let job: String
    public let contact: AgentPeerContact
    public let folder: URL?
    public let envelope: AgentJob.Envelope
    let elevated: [String]
    let session: String?
    let codexThread: String?
    let expects: String?
    let startedAt: Date
    let commission: AgentJob.Commission
    let attempt: JobAttempt
}

public enum JobHalt: Sendable { case stop, quit }

public struct JobRun: Sendable {
    let events: AsyncThrowingStream<JobEvent, Error>
    let halt: @Sendable (JobHalt) -> Void
}

public enum JobEvent: Sendable {
    case accepted
    case working(note: String, theirs: Bool = false)
    case stopUnconfirmed(String)
    case needsYou(JobPermissionRequest)
    case suspended(JobPermissionRequest)
    case answered(String?)
    case deliverable(JobDeliverable)
    case ended(JobOutcome, theirs: Bool = false)
}

public struct JobDeliverable: Sendable {
    public let artifacts: [URL]
    public let report: String?
    public let model: String?
    public let inventoryFailure: String?
    let sources: [String]?
    let partial: Bool
    public init(artifacts: [URL], report: String? = nil, model: String? = nil, inventoryFailure: String? = nil) {
        self.init(artifacts: artifacts, report: report, model: model, inventoryFailure: inventoryFailure, sources: nil)
    }

    init(artifacts: [URL], report: String? = nil, model: String? = nil, inventoryFailure: String? = nil, sources: [String]?, partial: Bool = false) {
        self.artifacts = artifacts; self.report = report; self.model = model; self.inventoryFailure = inventoryFailure
        self.sources = sources; self.partial = partial
    }

    static func partial(_ said: String?, model: String?, sources: [String]? = nil) -> JobDeliverable? {
        guard let said, !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return JobDeliverable(artifacts: [], report: said, model: model, sources: sources, partial: true)
    }
}

public enum JobOutcome: Codable, Sendable, Equatable {
    case finished
    case failed(String)
    case stopped(String)
    case interrupted(String)
    case unknown(String, lost: AgentJob.Sight.Why? = nil)
    case notSent(String)
}

public struct JobRefusal: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public protocol JobRunner: Sendable {
    func serves(_ contact: AgentPeerContact) -> Bool
    func start(_ job: JobStart) async throws -> JobRun
}
