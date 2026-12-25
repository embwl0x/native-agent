import Foundation
import NativeAgentCore
// Blueprint: | `ContextSelectionConfiguration.swift` | Context selector limits, ranking weights and named admission errors |
public enum ContextSelectionError: Error, Equatable, Sendable {
    case invalidCharacterBudget
    case requestedGenerationMismatch(requested: Int64, actual: Int64)
    case snapshotGenerationMismatch(snapshot: Int64, generation: Int64)
    case snapshotFingerprintMismatch
    case mandatoryUnavailable([ContextAtomID])
    case mandatoryBudgetExceeded(required: Int, limit: Int)
}
public struct ContextScoreWeights: Equatable, Sendable {
    public let lexicalExact: Double = 2.4
    public let tokenOverlap: Double = 1.7
    public let semanticCosine: Double = 4.0
    public let sharedIdentifiers: Double = 1.5
    public let activation: Double = 1.2
    public let authority: Double = 1.0
    public let confidence: Double = 0.8
    public let recency: Double = 0.5
    public let usefulness: Double = 0.7
    public let decay: Double = 0.5
    public let redundancyPenalty: Double = 1.1
    public let characterCostPenaltyCap: Double = 0.35
    public let messageCoverage: Double = 1.5
    public let diversityNewSourceBonus: Double = 0.14
    public let diversityNewKindBonus: Double = 0.10

    public init() {}
}
public struct ContextSelectionConfiguration: Equatable, Sendable {
    public let maximumCandidates: Int = 256
    public let maximumDynamicAtoms: Int = 12
    public let maximumAtomsPerSource: Int = 2
    public let maximumMemoryAtomsPerSource: Int = 1
    public let maximumAtomsPerKind: Int = 4
    public let maximumAtomsPerKindOverrides: [ContextAtomKind: Int] = [.memory: 8, .relationship: 4]
    public let minimumRelevance: Double = 0.05
    public let memorySemanticFloors: [String: Double] = ["bge-large-en-v1.5": 0.55]
    public let memoryRetoldMarks: [String: Double] = ["bge-large-en-v1.5": 0.9]
    public let shortMessageMemoryRowCap: Int = 6
    public let maximumTellings: Int = 3
    public static let memoryStandoutDeviations: Double = 2.0
    public static let ambientStandoutDeviations: Double = 3.0
    public let weights: ContextScoreWeights = ContextScoreWeights()

    public static let shortMessageWeight: Double = 2.0
    public static let topicWeight: Double = 0.2
    static let namingCoverage = topicWeight / shortMessageWeight

    public init() {}

    public func memorySemanticFloor(forModel modelID: String?) -> Double? {
        modelID.flatMap { memorySemanticFloors[$0] }
    }
    package func sameAskMark(forModel modelID: String?) -> Double {
        modelID.flatMap { memoryRetoldMarks[$0] } ?? 0.999
    }
    public func maximumAtoms(forKind kind: ContextAtomKind) -> Int {
        maximumAtomsPerKindOverrides[kind] ?? maximumAtomsPerKind
    }
}
