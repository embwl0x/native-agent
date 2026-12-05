import Foundation
// Blueprint: | `PeerPresenceBelief.swift` | Peer presence evidence and category |

public enum PeerPresenceCategory: String, Codable, Sendable, Equatable {
    case present
    case stale
    case unobserved
    case unavailable
}

public struct PeerPresenceBelief: Codable, Sendable, Equatable {
    public let category: PeerPresenceCategory
    public let metrics: BodyBeliefMetrics
    public let sourceUnavailable: String?

    public var compatibilityReachable: Bool { category == .present }

    public init(
        generatedAt: Date,
        evidence: [BodyEvidenceReference],
        staleAfter: TimeInterval = 36 * 60 * 60,
        sourceUnavailable: String? = nil
    ) {
        self.sourceUnavailable = sourceUnavailable
        let boundedStale = staleAfter.isFinite ? max(1, staleAfter) : 36 * 60 * 60
        let bounded = BodyBeliefMetrics.boundedEvidence(
            evidence.filter { $0.evidenceClass == .signedPeerContact },
            generatedAt: generatedAt
        )
        let receivedAt = bounded.first?.receivedAt
        let freshness = BodyBeliefMetrics.freshness(
            receivedAt: receivedAt,
            now: generatedAt,
            halfLife: boundedStale / 2,
            staleAfter: boundedStale
        )
        let estimate = receivedAt == nil ? 0.5 : freshness
        let uncertainty = receivedAt == nil ? 1 : 1 - freshness
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: estimate,
            uncertainty: uncertainty,
            freshness: freshness,
            evidence: bounded,
            nextMeaningfulExpiry: receivedAt?.addingTimeInterval(boundedStale)
        )
        self.category = sourceUnavailable == nil ? Self.derive(metrics: metrics) : .unavailable
    }

    private enum CodingKeys: String, CodingKey { case category, metrics, sourceUnavailable }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sourceUnavailable = try container.decodeIfPresent(String.self, forKey: .sourceUnavailable)
        self.sourceUnavailable = sourceUnavailable
        let decoded = try container.decode(BodyBeliefMetrics.self, forKey: .metrics)
        let metrics = BodyBeliefMetrics(
            generatedAt: decoded.generatedAt,
            estimate: decoded.estimate,
            uncertainty: decoded.uncertainty,
            freshness: decoded.freshness,
            evidence: decoded.evidence.filter { $0.evidenceClass == .signedPeerContact },
            nextMeaningfulExpiry: decoded.nextMeaningfulExpiry
        )
        self.metrics = metrics
        self.category = sourceUnavailable == nil ? Self.derive(metrics: metrics) : .unavailable
    }

    private static func derive(metrics: BodyBeliefMetrics) -> PeerPresenceCategory {
        guard metrics.receivedAt != nil else { return .unobserved }
        return metrics.freshness > 0 ? .present : .stale
    }
}
