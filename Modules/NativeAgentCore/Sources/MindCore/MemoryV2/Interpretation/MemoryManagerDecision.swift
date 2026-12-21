import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryManagerDecision.swift` | Memory judgment action, reviewed target, grounding and decision |

public enum MemoryManagerAction: String, Codable, Sendable, Equatable {
    case add
    case extend
    case update
    case skip
}

public struct MemoryManagerReviewedTarget: Codable, Sendable, Equatable {
    public let id: String
    public let fingerprint: String
    public let pending: Bool
}

public struct MemoryManagerGrounding: Codable, Sendable, Equatable {
    public enum Source: String, Codable, Sendable { case incoming, reply }
    public enum Attribution: String, Codable, Sendable { case speaker, agent, other }
    public let source: Source
    public let attribution: Attribution
    public let evidence: String
    public let eligible: Bool
    public let standing: Bool
}

public struct MemoryManagerDecision: Codable, Sendable, Equatable {
    public let statement: String
    public let kind: String
    public let whyItMatters: String
    public let confidence: Double
    public let action: MemoryManagerAction
    public let updatesId: String?
    public let correctionSubject: String?
    public let contextTopics: [String]?
    public let standingEvidence: String?
    public let due: Date?
    public let reviewedTarget: MemoryManagerReviewedTarget?
    public let grounding: MemoryManagerGrounding?

    public init(
        statement: String,
        kind: String,
        whyItMatters: String,
        confidence: Double,
        action: MemoryManagerAction,
        updatesId: String? = nil,
        correctionSubject: String? = nil,
        contextTopics: [String]? = nil,
        standingEvidence: String? = nil,
        due: Date? = nil,
        reviewedTarget: MemoryManagerReviewedTarget? = nil,
        grounding: MemoryManagerGrounding? = nil
    ) {
        self.statement = statement
        self.kind = kind
        self.whyItMatters = whyItMatters
        self.confidence = confidence
        self.action = action
        self.updatesId = updatesId
        self.correctionSubject = correctionSubject
        self.contextTopics = contextTopics
        self.standingEvidence = standingEvidence
        self.due = due
        self.reviewedTarget = reviewedTarget
        self.grounding = grounding
    }
}
