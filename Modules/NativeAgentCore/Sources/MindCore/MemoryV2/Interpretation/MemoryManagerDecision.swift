import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryManagerDecision.swift` | Memory judgment action, reviewed target, grounding and decision |

public enum MemoryManagerAction: String, Codable, Sendable, Equatable {
    case add
    case restate
    case extend
    case update
    case ended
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
    public let person: [String]?
}

public struct MemoryManagerPlan: Codable, Sendable, Equatable {
    public static let wordsCap = 60
    public let on: String?
    public let words: String
    public let ends: String?
    public let move: String?
}

package struct CorrectionTarget: Codable, Sendable, Equatable {
    package let turn: String?
    package let result: String
    package let at: Date
    package let action: String?
    package var part: String?
    package var version: String?
    package var delivered: Bool?

    package init(turn: String?, result: String, at: Date, action: String?) {
        self.turn = turn
        self.result = result
        self.at = at
        self.action = action
    }
}

struct CorrectionReview: Codable, Sendable {
    let agreement: MemoryManagerReviewedTarget?
    let evidence: String
    let target: CorrectionTarget?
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
    public let plan: MemoryManagerPlan?
    public let reviewedTarget: MemoryManagerReviewedTarget?
    public let grounding: MemoryManagerGrounding?
    package var challenged: CorrectionTarget?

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
        plan: MemoryManagerPlan? = nil,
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
        self.plan = plan
        self.reviewedTarget = reviewedTarget
        self.grounding = grounding
    }
}
