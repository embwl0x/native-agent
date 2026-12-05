import Foundation
import MindCore
import NativeAgentCore
// Blueprint: | `OrganismSnapshot+Validation.swift` | Validate organism sample freshness and readout bounds |

extension OrganismSnapshot {
    public func observatorySampleIsCurrent(now: Date, maximumSampleAge: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(generatedAt)
        return generatedAt.timeIntervalSinceReferenceDate.isFinite
            && now.timeIntervalSinceReferenceDate.isFinite
            && age >= -60 && age <= maximumSampleAge
    }

    public var observatoryValuesAreValid: Bool {
        (-1...1).contains(chemicalState.warmth) && [
            chemicalState.vigilance,
            chemicalState.coherence,
            chemicalState.confidence,
            chemicalState.fatigue,
            chemicalState.agency,
            fieldSummary.strongestEdgeWeight,
            fieldSummary.totalCharge,
            fieldSummary.averageUncertainty,
            predictionSummary.peripheralUncertainty,
            predictionSummary.strategyCaution,
            predictionSummary.bodyConfidence.toolPath,
            predictionSummary.bodyConfidence.providerPath,
            predictionSummary.bodyConfidence.phonePath,
            residualRepairOpportunity.pressure,
        ].allSatisfy(\.isFinite)
    }
}
