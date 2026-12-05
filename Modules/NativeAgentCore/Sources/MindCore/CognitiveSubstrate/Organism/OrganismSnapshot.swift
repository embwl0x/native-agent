import Foundation
// Blueprint: | `OrganismSnapshot.swift` | Frozen snapshot of chemistry, pressure and body schema |

public struct OrganismSnapshot: Sendable, Equatable {
    public var generatedAt: Date
    public var enabled: Bool
    public var chemicalState: ChemicalState
    public var bodySchema: BodySchema
    public var fieldSummary: OrganismFieldSummary
    public var predictionSummary: OrganismPredictionSummary
    public var dreamRepairSummary: OrganismDreamRepairSummary
    public var residualRepairOpportunity: OrganismResidualRepairOpportunity
    public var capabilityBeliefs: [OrganismCapabilityBelief]
    public var projectedBodyLine: String?
    public var signalCount: Int
    public var lastSignalAt: Date?

    public init(
        generatedAt: Date,
        enabled: Bool,
        chemicalState: ChemicalState,
        bodySchema: BodySchema,
        fieldSummary: OrganismFieldSummary = .empty,
        predictionSummary: OrganismPredictionSummary = .empty,
        dreamRepairSummary: OrganismDreamRepairSummary = .empty,
        residualRepairOpportunity: OrganismResidualRepairOpportunity? = nil,
        capabilityBeliefs: [OrganismCapabilityBelief] = [],
        projectedBodyLine: String? = nil,
        signalCount: Int,
        lastSignalAt: Date?
    ) {
        self.generatedAt = generatedAt
        self.enabled = enabled
        self.chemicalState = chemicalState
        self.bodySchema = bodySchema
        self.fieldSummary = fieldSummary
        self.predictionSummary = predictionSummary
        self.dreamRepairSummary = dreamRepairSummary
        self.residualRepairOpportunity = residualRepairOpportunity ?? .empty(at: generatedAt)
        self.capabilityBeliefs = Array(capabilityBeliefs.prefix(OrganismPredictionKind.allCases.count))
        self.projectedBodyLine = projectedBodyLine
        self.signalCount = max(0, signalCount)
        self.lastSignalAt = lastSignalAt
    }
}
