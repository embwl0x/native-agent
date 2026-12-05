import Foundation
// Blueprint: | `ResourcePressureReading.swift` | Resource pressure evidence and projection |

public struct ResourcePressureReading: Codable, Sendable, Equatable {
    public let category: OrganismResourcePressure
    public let metrics: BodyBeliefMetrics
    public let thermalPressure: OrganismResourcePressure

    public init(
        generatedAt: Date,
        thermalPressure: OrganismResourcePressure,
        evidence: [BodyEvidenceReference]
    ) {
        // Only heat changes resource pressure; Low Power Mode does not budget work.
        self.thermalPressure = thermalPressure
        self.category = thermalPressure
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: Self.estimate(category),
            uncertainty: 0,
            freshness: 1,
            evidence: evidence,
            observedAt: generatedAt,
            receivedAt: generatedAt
        )
    }

    private enum CodingKeys: String, CodingKey {
        case category, metrics, thermalPressure
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let thermal = try container.decode(OrganismResourcePressure.self, forKey: .thermalPressure)
        let decodedMetrics = try container.decode(BodyBeliefMetrics.self, forKey: .metrics)
        self.thermalPressure = thermal
        self.category = thermal
        self.metrics = BodyBeliefMetrics(
            generatedAt: decodedMetrics.generatedAt,
            estimate: Self.estimate(category),
            uncertainty: 0,
            freshness: 1,
            evidence: decodedMetrics.evidence,
            observedAt: decodedMetrics.observedAt,
            receivedAt: decodedMetrics.receivedAt,
            nextMeaningfulExpiry: nil
        )
    }

    private static func estimate(_ pressure: OrganismResourcePressure) -> Double {
        switch pressure {
        case .nominal: 0
        case .elevated: 1.0 / 3.0
        case .high: 2.0 / 3.0
        case .critical: 1
        }
    }

}
