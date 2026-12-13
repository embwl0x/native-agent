import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `AdaptiveMemoryValues.swift` | Adaptive candidates, extraction evidence, observation and shared hygiene vocabulary |
public struct AdaptiveCandidate: Sendable, Equatable {
    public let content: String
    public let score: Double
    public let kind: String
    public init(content: String, score: Double, kind: String) {
        self.content = content
        self.score = score
        self.kind = kind
    }
}
public enum MemorySemanticExtractionStatus: String, Sendable {
    case unavailable, emptyInput, succeeded, failed, timedOut, skipped
    case deferred
}
public struct AdaptiveExtractionReport: Sendable {
    public let candidates: [AdaptiveCandidate]
    public let semanticStatus: MemorySemanticExtractionStatus
    public let semanticCandidateCount: Int
    public let failure: AfterTurnMemoryFailure?
    public init(candidates: [AdaptiveCandidate], semanticStatus: MemorySemanticExtractionStatus,
                semanticCandidateCount: Int = 0, failure: AfterTurnMemoryFailure? = nil) {
        self.candidates = candidates
        self.semanticStatus = semanticStatus
        self.semanticCandidateCount = max(0, semanticCandidateCount)
        self.failure = failure
    }
}
public struct AdaptiveMemoryObservation: Sendable {
    public let proposals: [ProposalRecord]
    public internal(set) var extraction: AdaptiveExtractionReport
    public let savedCorrectionCount: Int
    public let pendingCorrectionCount: Int
    public let failedCorrectionCount: Int
    var stagingFailed = false
    var correctionProfileUnavailable = false
    var interpretation: AfterTurnInterpretation? = nil
    init(
        proposals: [ProposalRecord],
        extraction: AdaptiveExtractionReport,
        savedCorrectionCount: Int = 0,
        pendingCorrectionCount: Int = 0,
        failedCorrectionCount: Int = 0,
        stagingFailed: Bool = false
    ) {
        self.proposals = proposals
        self.extraction = extraction
        self.savedCorrectionCount = savedCorrectionCount
        self.pendingCorrectionCount = pendingCorrectionCount
        self.failedCorrectionCount = failedCorrectionCount
        self.stagingFailed = stagingFailed
    }
}
enum AdaptiveCandidateHygiene {
    static func mentionsAssistant(_ subject: Set<String>, activeName: String, components: (String) -> Set<String>) -> Bool {
        ["assistant", activeName].contains { !subject.isDisjoint(with: components($0)) }
    }
}
