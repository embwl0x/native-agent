import Foundation
// Blueprint: | `ResourcePressureReading.swift` | Resource pressure evidence and projection |

public struct ResourcePressureReading: Sendable, Equatable {
    public let category: OrganismResourcePressure
    public let metrics: BodyBeliefMetrics
    public let thermalPressure: OrganismResourcePressure

    public init(
        generatedAt: Date,
        thermalPressure: OrganismResourcePressure,
        evidence: [BodyEvidenceReference]
    ) {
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

    private static func estimate(_ pressure: OrganismResourcePressure) -> Double {
        switch pressure {
        case .nominal: 0
        case .elevated: 1.0 / 3.0
        case .high: 2.0 / 3.0
        case .critical: 1
        }
    }

}
