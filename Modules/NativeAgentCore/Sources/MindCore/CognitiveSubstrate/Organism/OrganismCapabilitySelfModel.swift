import Foundation
// Blueprint: | `OrganismCapabilitySelfModel.swift` | `OrganismCapabilitySelfModel` enum; `beliefs` |

public struct OrganismCapabilityBelief: Sendable, Equatable, Identifiable {
    public enum EvidenceBasis: String, Sendable, Equatable {
        case cumulativeOutcomes = "cumulative_outcomes"
        case unobserved
    }
    public var id: String { kind.rawValue }
    public var kind: OrganismPredictionKind
    public var successLikelihood: Double
    public var uncertainty: Double
    public var evidenceCount: Int
    public var resolvedEvidenceCount: Int
    public var expiredEvidenceCount: Int
    public var freshness: Double
    public var lastEvidenceAt: Date?
    public var evidenceBasis: EvidenceBasis

    public init(
        kind: OrganismPredictionKind,
        successLikelihood: Double,
        uncertainty: Double,
        evidenceCount: Int,
        resolvedEvidenceCount: Int,
        expiredEvidenceCount: Int,
        freshness: Double,
        lastEvidenceAt: Date? = nil,
        evidenceBasis: EvidenceBasis
    ) {
        self.kind = kind
        self.successLikelihood = successLikelihood.clamped01()
        self.uncertainty = uncertainty.clamped01()
        self.evidenceCount = max(0, evidenceCount)
        self.resolvedEvidenceCount = max(0, resolvedEvidenceCount)
        self.expiredEvidenceCount = max(0, expiredEvidenceCount)
        self.freshness = freshness.clamped01()
        self.lastEvidenceAt = lastEvidenceAt
        self.evidenceBasis = evidenceBasis
    }
}

public enum OrganismCapabilitySelfModel {
    public static let freshnessHalfLife: TimeInterval = 7 * 24 * 60 * 60
    public static let evidenceHalfLife: TimeInterval = freshnessHalfLife

    public static func beliefs(
        ledger: OrganismPredictionLedger,
        at now: Date
    ) -> [OrganismCapabilityBelief] {
        OrganismPredictionKind.allCases.filter(\.contributesToCapabilityBelief).map { kind in
            let cumulative = ledger.outcomeCountsByKind[kind.rawValue]
            let weights = cumulative?.weights
            let expiredWeight = weights?.expired ?? 0
            let bodyPrior = 0.5
            let priorStrength = 8.0
            let posterior = weights.map {
                ($0.satisfied + bodyPrior * priorStrength)
                    / ($0.satisfied + $0.violated + priorStrength)
            } ?? bodyPrior
            let resolvedWeight = weights.map { $0.satisfied + $0.violated }
                ?? 0
            let evidenceWeight = weights.map { $0.satisfied + $0.violated + $0.expired }
                ?? 0
            let resolutionUncertainty = 1 / sqrt(resolvedWeight + 1)
            let missingEvidencePenalty = evidenceWeight <= 0
                ? 0
                : expiredWeight / (evidenceWeight + priorStrength)
            let uncertainty = max(
                cumulative == nil ? 0.5 : 0,
                max(resolutionUncertainty, missingEvidencePenalty)
            )
            let last = cumulative?.lastEvidenceAt
            let freshness = last.map {
                OrganismAnalyticDecay(
                    valueAtAnchor: 1,
                    halfLife: freshnessHalfLife,
                    anchoredAt: $0
                ).value(at: now)
            } ?? 0
            return OrganismCapabilityBelief(
                kind: kind,
                successLikelihood: (posterior).clamped01(),
                uncertainty: (uncertainty).clamped01(),
                evidenceCount: displayedCount(evidenceWeight),
                resolvedEvidenceCount: displayedCount(resolvedWeight),
                expiredEvidenceCount: displayedCount(expiredWeight),
                freshness: (freshness).clamped01(),
                lastEvidenceAt: last,
                evidenceBasis: cumulative == nil ? .unobserved : .cumulativeOutcomes
            )
        }
    }

    private static func displayedCount(_ weight: Double) -> Int {
        guard weight > 0 else { return 0 }
        return Int(exactly: weight.rounded()) ?? Int.max
    }
}
