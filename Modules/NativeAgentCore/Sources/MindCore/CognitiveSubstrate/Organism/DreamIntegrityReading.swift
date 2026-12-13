import Foundation
// Blueprint: | `DreamIntegrityReading.swift` | Dream integrity evidence and category |

public enum DreamIntegrityCategory: String, Codable, Sendable, Equatable {
    case healthy
    case stale
    case idle
    case unavailable
    case unknown
}

public struct DreamIntegrityReading: Sendable, Equatable {
    public let category: DreamIntegrityCategory
    public let metrics: BodyBeliefMetrics
    public let storeAvailable: Bool

    public var compatibilityHealthy: Bool? {
        switch category {
        case .healthy, .idle: true
        case .stale, .unavailable: false
        case .unknown: nil
        }
    }

    public init(
        generatedAt: Date,
        storeAvailable: Bool,
        completionEvidence: [BodyEvidenceReference],
        staleAfter: TimeInterval = 10 * 24 * 60 * 60
    ) {
        self.storeAvailable = storeAvailable
        let bounded = BodyBeliefMetrics.boundedEvidence(completionEvidence, generatedAt: generatedAt)
        let last = bounded.first?.receivedAt
        let freshness = BodyBeliefMetrics.freshness(
            receivedAt: last,
            now: generatedAt,
            halfLife: max(1, staleAfter / 2),
            staleAfter: staleAfter
        )
        let estimate = !storeAvailable ? 0 : (last == nil ? 0.75 : freshness)
        let uncertainty = storeAvailable && last == nil ? 0.25 : 0
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: estimate,
            uncertainty: uncertainty,
            freshness: freshness,
            evidence: bounded,
            nextMeaningfulExpiry: last?.addingTimeInterval(staleAfter)
        )
        self.category = Self.derive(storeAvailable: storeAvailable, metrics: metrics)
    }

    private static func derive(
        storeAvailable: Bool,
        metrics: BodyBeliefMetrics
    ) -> DreamIntegrityCategory {
        guard storeAvailable else { return .unavailable }
        guard metrics.receivedAt != nil else { return .idle }
        return metrics.freshness > 0 ? .healthy : .stale
    }
}
