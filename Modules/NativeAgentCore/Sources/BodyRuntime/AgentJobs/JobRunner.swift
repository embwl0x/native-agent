import Foundation
// Blueprint: | `JobRunner.swift` | Job runner contract with start inputs, events, deliverables, outcomes, a restart that leaves the job open, and refusal. |

public struct JobStart: Sendable {
    public let job: String
    public let contact: AgentPeerContact
    public let brief: String
    public let folder: URL?
    public let envelope: AgentJob.Envelope
    let elevated: [String]
    public let handle: @Sendable (String) throws -> Void
}

public enum JobEvent: Sendable {
    case started(session: String)
    case working(note: String)
    case needsYou(JobPermissionRequest)
    case deliverable(JobDeliverable)
    case ended(JobOutcome, session: String? = nil)
    case interrupted(String)
}

public struct JobDeliverable: Sendable {
    public let artifacts: [URL]
    public let report: String?
    public let model: String?
    public let inventoryFailure: String?
    let sources: [String]?
    public init(artifacts: [URL], report: String? = nil, model: String? = nil, inventoryFailure: String? = nil) {
        self.init(artifacts: artifacts, report: report, model: model, inventoryFailure: inventoryFailure, sources: nil)
    }

    init(artifacts: [URL], report: String? = nil, model: String? = nil, inventoryFailure: String? = nil, sources: [String]?) {
        self.artifacts = artifacts; self.report = report; self.model = model; self.inventoryFailure = inventoryFailure
        self.sources = sources
    }
}

public enum JobOutcome: Sendable, Equatable {
    case finished
    case failed(String)
    case stopped(String)
}

public struct JobRefusal: Error, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public protocol JobRunner: Sendable {
    func serves(_ contact: AgentPeerContact) -> Bool
    func start(_ job: JobStart) async throws -> AsyncThrowingStream<JobEvent, Error>
    func resume(_ job: JobStart, session: String) async throws -> AsyncThrowingStream<JobEvent, Error>
    func cancel(session: String) async throws
}
