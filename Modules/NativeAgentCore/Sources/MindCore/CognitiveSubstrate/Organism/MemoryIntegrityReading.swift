import Foundation
// Blueprint: | `MemoryIntegrityReading.swift` | Memory integrity evidence and category |

public enum MemoryIntegrityCategory: String, Codable, Sendable, Equatable {
    case healthy
    case degraded
    case unavailable
    case unknown
}

public struct MemoryIntegrityReading: Codable, Sendable, Equatable {
    public let category: MemoryIntegrityCategory
    public let metrics: BodyBeliefMetrics

    public var compatibilityHealthy: Bool? {
        switch category {
        case .healthy: true
        case .degraded, .unavailable: false
        case .unknown: nil
        }
    }

    public init(
        generatedAt: Date,
        storeAvailable: Bool,
        maintenanceSucceeded: Bool?,
        evidence: [BodyEvidenceReference]
    ) {
        let estimate = storeAvailable ? (maintenanceSucceeded == false ? 0.25 : 1) : 0
        let uncertainty = 0.0
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: estimate,
            uncertainty: uncertainty,
            freshness: evidence.isEmpty ? 0 : 1,
            evidence: evidence
        )
        self.category = Self.derive(estimate: metrics.estimate, uncertainty: metrics.uncertainty)
    }

    private enum CodingKeys: String, CodingKey { case category, metrics }
    public init(from decoder: Decoder) throws {
        let metrics = try decoder.container(keyedBy: CodingKeys.self)
            .decode(BodyBeliefMetrics.self, forKey: .metrics)
        self.metrics = metrics
        self.category = Self.derive(estimate: metrics.estimate, uncertainty: metrics.uncertainty)
    }

    private static func derive(estimate: Double, uncertainty: Double) -> MemoryIntegrityCategory {
        if uncertainty >= 0.75 { return .unknown }
        if estimate >= 0.75 { return .healthy }
        if estimate > 0 { return .degraded }
        return .unavailable
    }
}
