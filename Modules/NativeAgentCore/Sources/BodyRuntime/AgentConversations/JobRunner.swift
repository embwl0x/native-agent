import Foundation
// Blueprint: | `JobRunner.swift` | Job runner contract with start inputs, events, deliverables, outcomes and refusal. |

/// Everything the organ may know and touch for one job. The stem never passes a model: the organ's model is set in that agent's own config.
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
    /// Exactly one, last.
    case ended(JobOutcome, session: String? = nil)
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

/// One transport's way to give a whole agent a job. A door launches the organ in `folder` bounded by `envelope` (writes only in that folder when
/// `writes`, no network unless `network`), routes the organ's permission requests to the agent's broker, and reports through the stream. Cancelling the task
/// that consumes the stream ends the stream; a door stops its organ when its stream terminates.
public protocol JobRunner: Sendable {
    func serves(_ contact: AgentPeerContact) -> Bool
    /// Throws `JobRefusal` when nothing ran; any other error means the organ may have started.
    func start(_ job: JobStart) async throws -> AsyncThrowingStream<JobEvent, Error>
    func resume(_ job: JobStart, session: String) async throws -> AsyncThrowingStream<JobEvent, Error>
    func cancel(session: String) async throws
}
