import Foundation
// Blueprint: | `ProviderPathEstimate.swift` | Provider path estimate, belief category and codec |

public enum ProviderPathBeliefState: String, Codable, Sendable, Equatable {
    case healthy
    case brittle
    case uncertain
    case stale
    case unobserved
}

public struct ProviderPathEstimate: Codable, Sendable, Equatable {
    public let generatedAt: Date
    public let estimate: Double
    public let freshness: Double
    public let uncertainty: Double
    public let evidenceCount: Int
    public let newestEvidenceAt: Date?
    public let state: ProviderPathBeliefState
    public let bodySchemaProvidersHealthy: Bool?

    public init(
        generatedAt: Date,
        estimate: Double,
        freshness: Double,
        uncertainty: Double,
        evidenceCount: Int,
        newestEvidenceAt: Date?
    ) {
        self.generatedAt = generatedAt
        self.estimate = estimate.finiteClamped01(fallback: 0.5)
        self.freshness = freshness.finiteClamped01(fallback: 0)
        self.uncertainty = uncertainty.finiteClamped01(fallback: 1)
        self.evidenceCount = min(10_000, max(0, evidenceCount))
        self.newestEvidenceAt = newestEvidenceAt
        let derived = Self.categorize(
            estimate: self.estimate,
            freshness: self.freshness,
            uncertainty: self.uncertainty,
            evidenceCount: self.evidenceCount
        )
        self.state = derived.state
        self.bodySchemaProvidersHealthy = derived.compatibility
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, estimate, freshness, uncertainty, evidenceCount
        case newestEvidenceAt, state
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            generatedAt: try container.decode(Date.self, forKey: .generatedAt),
            estimate: try container.decode(Double.self, forKey: .estimate),
            freshness: try container.decode(Double.self, forKey: .freshness),
            uncertainty: try container.decode(Double.self, forKey: .uncertainty),
            evidenceCount: try container.decode(Int.self, forKey: .evidenceCount),
            newestEvidenceAt: try container.decodeIfPresent(Date.self, forKey: .newestEvidenceAt)
        )
        _ = try container.decode(ProviderPathBeliefState.self, forKey: .state)
    }

    private static func categorize(
        estimate: Double,
        freshness: Double,
        uncertainty: Double,
        evidenceCount: Int
    ) -> (state: ProviderPathBeliefState, compatibility: Bool?) {
        guard evidenceCount > 0 else { return (.unobserved, nil) }
        if freshness < 0.05 { return (.stale, nil) }
        if uncertainty > 0.55 || (0.35...0.65).contains(estimate) {
            return (.uncertain, nil)
        }
        return estimate > 0.65 ? (.healthy, true) : (.brittle, false)
    }
}
