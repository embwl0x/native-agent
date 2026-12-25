import Foundation
import NativeAgentShared
import SenseCore
import PersistenceCore

// Blueprint: | `CognitiveReflection.swift` | Captured reflection provenance, judgment, request, receipts and observatory values |
public struct CognitiveReflectionCause: Codable, Sendable, Equatable {
    public var text: String
    public var sourcePeerIds: [String]?
    public var sourceNodeIds: [UUID]
    public var sourceRefs: [String]

    public init(text: String, sourcePeerIds: [String]? = nil, sourceNodeIds: [UUID] = [], sourceRefs: [String] = []) {
        self.text = text
        self.sourcePeerIds = sourcePeerIds
        self.sourceNodeIds = sourceNodeIds
        self.sourceRefs = sourceRefs
    }
    public init(text: String, sources: [String], material: [String: Self]) {
        self.init(text: text,
            sourcePeerIds: sources.isEmpty ? nil : Self.unionPeerIds(sources.map { material[$0]?.sourcePeerIds }),
            sourceRefs: Array(Set(sources + sources.flatMap { material[$0]?.sourceRefs ?? [] })).sorted())
    }
    public static func unionPeerIds(_ inputs: [[String]?]) -> [String]? {
        guard inputs.allSatisfy({ $0 != nil }) else { return nil }
        return Array(Set(inputs.compactMap { $0 }.flatMap { $0 })).sorted()
    }
}
public struct CognitiveReflectionJudgment: Codable, Sendable, Equatable {
    public var reflection: String
    public var affect: Double?
    public var view: CognitiveCare.Stance?
    public var takeaway: String?
    public var question: String?
    public var sources: [String]
    public var care: String?

    public func validate(material: [String: CognitiveReflectionCause], cares: [CognitiveCareLine]) throws {
        if let care {
            let key = care.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard key == "new" || cares.contains(where: { $0.key.lowercased() == key }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: [],
                    debugDescription: "Invalid reflection care target: \(care) was not offered."))
            }
        }
        func refuse(_ why: String) -> DecodingError {
            .dataCorrupted(.init(codingPath: [], debugDescription: "Invalid reflection judgment: " + why))
        }
        guard affect.map({ $0.isFinite && (-1...1).contains($0) }) ?? true else { throw refuse("affect must be -1...1 or null.") }
        if let view {
            guard [view.text, view.because, view.wouldChangeMind].allSatisfy({
                $0.trimmedNonEmpty != nil && $0.count <= CognitiveCare.stanceCharacters
            }) else {
                throw refuse("a view needs its text, because and wouldChangeMind, each at most \(CognitiveCare.stanceCharacters) characters.")
            }
        }
        if let takeaway {
            guard !takeaway.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw refuse("the takeaway is blank.") }
            guard takeaway.count <= 240 else { throw refuse("the takeaway is \(takeaway.count) characters; at most 240.") }
        }
        if let question {
            guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw refuse("the question is blank.") }
            guard question.count <= CognitiveCare.openCharacters else {
                throw refuse("the question is \(question.count) characters; at most \(CognitiveCare.openCharacters).")
            }
        }
        let unknown = Set(sources).subtracting(material.keys).count
        guard unknown == 0 else { throw refuse("\(unknown) of \(sources.count) cited sources were not among the supplied causes.") }
        guard (view == nil && takeaway == nil && question == nil) || !sources.isEmpty else {
            throw refuse("a view, takeaway or question must cite at least one supplied cause.")
        }
    }
}
public struct CognitiveReflectionRequest: Codable, Sendable, Equatable {
    public var reservationId: UUID?
    public var reason: String
    public var prompt: String
    public var surface: String
    public var model: String
    public var provider: String
    public var reasoningEffort: String
    public var requestedAt: Date
    public var sourceNodeIds: [UUID]

    public var sourcePeerIds: [String]?
    public var material: [String: CognitiveReflectionCause]
    public var cares: [CognitiveCareLine]

    public init(
        reservationId: UUID? = nil,
        reason: String,
        prompt: String,
        surface: String = "cognition_reflection",
        model: String = "",
        provider: String = "",
        reasoningEffort: String = "high",
        requestedAt: Date,
        sourceNodeIds: [UUID] = [],
        sourcePeerIds: [String]? = nil,
        material: [String: CognitiveReflectionCause] = [:],
        cares: [CognitiveCareLine] = []
    ) {
        self.reservationId = reservationId
        self.reason = reason
        self.prompt = prompt
        self.surface = surface
        self.model = model
        self.provider = provider
        self.reasoningEffort = reasoningEffort
        self.requestedAt = requestedAt
        self.sourceNodeIds = sourceNodeIds
        self.sourcePeerIds = sourcePeerIds
        self.material = material
        self.cares = cares
    }
}
public struct CognitiveReflectionReceipt: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var request: CognitiveReflectionRequest
    public var resultSummary: String
    public var provider: String
    public var createdAt: Date
    public var cancelled: Bool
    public var estimatedPromptTokens: Int
    public var estimatedResultTokens: Int
    public var estimatedCostUnits: Double
    public var affectedCareIDs: [UUID]
    public var judgment: CognitiveReflectionJudgment?
    public var dispositionSaveFailed: Bool
    public var careIntegrationPending: Bool?
    public var integrationEpoch: UInt64?
    public var integrationSkipped: String?
    public var journalPending: Bool?

    var owesSettlement: Bool { careIntegrationPending == true || dispositionSaveFailed || journalPending == true }
    var persistenceStatus: String { owesSettlement ? "owed" : (cancelled ? "cancelled" : "recorded") }

    public init(
        id: UUID,
        request: CognitiveReflectionRequest,
        resultSummary: String,
        provider: String,
        createdAt: Date,
        cancelled: Bool = false,
        estimatedPromptTokens: Int = 0,
        estimatedResultTokens: Int = 0,
        estimatedCostUnits: Double = 0,
        affectedCareIDs: [UUID] = [],
        judgment: CognitiveReflectionJudgment? = nil,
        dispositionSaveFailed: Bool = false,
        careIntegrationPending: Bool? = nil,
        integrationEpoch: UInt64? = nil,
        integrationSkipped: String? = nil
    ) {
        self.id = id
        self.request = request
        self.resultSummary = resultSummary
        self.provider = provider
        self.createdAt = createdAt
        self.cancelled = cancelled
        self.estimatedPromptTokens = max(0, estimatedPromptTokens)
        self.estimatedResultTokens = max(0, estimatedResultTokens)
        self.estimatedCostUnits = max(0, estimatedCostUnits)
        self.affectedCareIDs = affectedCareIDs
        self.judgment = judgment
        self.dispositionSaveFailed = dispositionSaveFailed
        self.careIntegrationPending = careIntegrationPending
        self.integrationEpoch = integrationEpoch
        self.integrationSkipped = integrationSkipped
    }
}
public struct CognitiveReceiptRecord: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var kind: String
    public var payload: JSONValue
    public var createdAt: Date

    public init(
        id: UUID,
        kind: String,
        payload: JSONValue,
        createdAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.createdAt = createdAt
    }
}
public struct CognitiveObservatorySnapshot: Sendable, Equatable {
    public var generatedAt: Date
    public var nodeCount: Int
    public var workspaceCount: Int
    public var episodeCount: Int
    public var reflectionCount: Int
    public var affect: CognitiveAffectState
    public var ablations: [String: Bool]

    public init(
        generatedAt: Date,
        nodeCount: Int,
        workspaceCount: Int,
        episodeCount: Int,
        reflectionCount: Int,
        affect: CognitiveAffectState,
        ablations: [String: Bool]
    ) {
        self.generatedAt = generatedAt
        self.nodeCount = nodeCount
        self.workspaceCount = workspaceCount
        self.episodeCount = episodeCount
        self.reflectionCount = reflectionCount
        self.affect = affect
        self.ablations = ablations
    }
}
