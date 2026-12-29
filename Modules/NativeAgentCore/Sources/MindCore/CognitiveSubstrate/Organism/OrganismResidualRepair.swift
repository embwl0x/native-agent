import Foundation
// Blueprint: | `OrganismResidualRepair.swift` | `OrganismResidualRepair` enum; `combinedPressure`, `opportunity` |

public struct OrganismResidualRepairOpportunity: Sendable, Equatable {
    public var generatedAt: Date
    public var pressure: Double
    public var components: OrganismSleepPressureComponents
    public var fieldUncertaintyResidual: Double
    public var evidenceCount: Int
    public var chargedNodeIDs: [String]
    public var noisyEdgeIDs: [String]
    public var quietUntil: Date?
    public var nextRepairAt: Date?
    public var nextWakeAt: Date?
    public var ready: Bool

    public init(
        generatedAt: Date,
        pressure: Double = 0,
        components: OrganismSleepPressureComponents = .init(),
        fieldUncertaintyResidual: Double = 0,
        evidenceCount: Int = 0,
        chargedNodeIDs: [String] = [],
        noisyEdgeIDs: [String] = [],
        quietUntil: Date? = nil,
        nextRepairAt: Date? = nil,
        nextWakeAt: Date? = nil,
        ready: Bool = false
    ) {
        self.generatedAt = generatedAt
        self.pressure = pressure.finiteClamped01()
        self.components = components
        self.fieldUncertaintyResidual = fieldUncertaintyResidual.finiteClamped01()
        self.evidenceCount = max(0, evidenceCount)
        self.chargedNodeIDs = Array(chargedNodeIDs.prefix(4))
        self.noisyEdgeIDs = Array(noisyEdgeIDs.prefix(4))
        self.quietUntil = quietUntil
        self.nextRepairAt = nextRepairAt
        self.nextWakeAt = nextWakeAt
        self.ready = ready
    }

    public static func empty(at date: Date) -> Self { Self(generatedAt: date) }
}

public enum OrganismResidualRepair {
    public static let minimumPressure = 0.30
    public static let quietInterval: TimeInterval = 2 * 60
    public static let predictionHalfLife: TimeInterval = 6 * 60 * 60

    public static func combinedPressure(
        _ components: OrganismSleepPressureComponents
    ) -> Double {
        let product = (1 - 0.30 * components.predictionResidual)
            * (1 - 0.25 * components.transitionSurprise)
            * (1 - 0.20 * components.contradictionResidual)
            * (1 - 0.15 * components.fieldChargeResidual)
            * (1 - 0.10 * components.calibrationResidual)
        return (1 - product).clamped01()
    }

    private static func consider<T>(_ value: T, for best: inout [T], before: (T, T) -> Bool) {
        let index = best.firstIndex { before(value, $0) } ?? best.count
        guard index < 4 else { return }
        if best.count == 4 { best.removeLast() }
        best.insert(value, at: index)
    }

    public static func opportunity(
        ledger: OrganismPredictionLedger,
        field: OrganismField,
        repairState: OrganismDreamRepairState,
        lastSignalAt: Date?,
        at now: Date,
        satisfyWait: Bool = false
    ) -> OrganismResidualRepairOpportunity {
        let lastRepairAt = repairState.lastReceipt?.generatedAt
        let acknowledgedFieldGeneration = repairState.lastReceipt?.sourceFieldGeneration ?? 0
        let hasUnrepairedFieldMutation = field.mutationGeneration > acknowledgedFieldGeneration
        var unresolvedPredictions: [OrganismPrediction] = []
        var resolved = false, pendingPredictionDue: Date?
        var lastEvidence = field.lastUpdatedAt.flatMap { $0 <= now ? $0 : nil }
        for row in ledger.predictions.values {
            if row.status != .pending { resolved = true }
            if row.status == .violated || row.status == .expired {
                unresolvedPredictions.append(row)
                if row.lastUpdatedAt <= now { lastEvidence = max(lastEvidence ?? row.lastUpdatedAt, row.lastUpdatedAt) }
            } else if row.status == .pending, row.horizon?.peerJobID == nil, row.dueAt > now {
                pendingPredictionDue = min(pendingPredictionDue ?? row.dueAt, row.dueAt)
            }
        }
        unresolvedPredictions.sort { $0.id < $1.id }
        let residuals = unresolvedPredictions.reduce(into: (pressure: 0.0, surprise: 0.0)) { totals, prediction in
            let violated = prediction.status == .violated
            func decayed(_ base: Double) -> Double {
                OrganismAnalyticDecay(valueAtAnchor: base, halfLife: predictionHalfLife,
                    anchoredAt: prediction.lastUpdatedAt).value(at: now)
            }
            totals.pressure += decayed(violated ? max(0.50, prediction.confidence) : max(0.35, prediction.uncertainty))
            totals.surprise += decayed(violated ? max(0.45, prediction.confidence) : max(0.25, prediction.uncertainty))
        }

        var charged: [OrganismNode] = [], noisy: [OrganismEdge] = []
        var charge = 0.0, maximumCharge = 0.0, high = 0, uncertainty = 0.0
        for node in field.nodes.values {
            charge += node.charge
            maximumCharge = max(maximumCharge, node.charge)
            if node.activation >= 0.80 { high += 1 }
            if hasUnrepairedFieldMutation && OrganismDreamRepair.hasRepairableCharge(node) {
                consider(node, for: &charged) { $0.charge == $1.charge ? $0.id < $1.id : $0.charge > $1.charge }
            }
        }
        for edge in field.edges.values {
            uncertainty += edge.uncertainty
            if hasUnrepairedFieldMutation && OrganismDreamRepair.hasRepairableNoise(edge) {
                consider(edge, for: &noisy) { $0.uncertainty == $1.uncertainty ? $0.id < $1.id : $0.uncertainty > $1.uncertainty }
            }
        }
        let hasTargets = !charged.isEmpty || !noisy.isEmpty
        let nodeCount = Double(max(1, field.nodes.count))
        let averageCharge = charge / nodeCount
        let highActivationRatio = Double(high) / nodeCount
        let averageUncertainty = uncertainty / Double(max(1, field.edges.count))
        let fieldCharge = min(1,
            0.45 * maximumCharge
                + 0.25 * averageCharge
                + 0.20 * averageUncertainty
                + 0.10 * highActivationRatio
        )
        let fieldUncertainty = min(1, noisy.reduce(0.0) {
            $0 + (max($1.uncertainty, $1.eligibility) * 0.14)
        })

        let correctionNode = field.nodes["signal:correctionReceived"]
        let derivedContradiction = correctionNode.map { max($0.charge, $0.activation * 0.5) } ?? 0
        let bodyConfidenceMean = (
            ledger.bodyConfidence.providerPath
                + ledger.bodyConfidence.toolPath
                + ledger.bodyConfidence.phonePath
                + ledger.bodyConfidence.approvalPath
                + ledger.bodyConfidence.workflowPath
        ) / 5
        let derivedCalibration = !resolved
            ? 0
            : min(1, 0.55 * ledger.strategyCaution + 0.45 * (1 - bodyConfidenceMean))
        let components = OrganismSleepPressureComponents(
            predictionResidual: min(1, residuals.pressure),
            transitionSurprise: min(1, residuals.surprise),
            contradictionResidual: derivedContradiction,
            fieldChargeResidual: max(fieldCharge, fieldUncertainty),
            calibrationResidual: derivedCalibration
        )
        let measuredPressure = combinedPressure(components)
        let measuredLocalRepairPressure = min(
            1,
            components.predictionResidual + components.fieldChargeResidual + fieldUncertainty
        )
        let localRepairPressure = repairState.lastReceipt != nil && hasTargets
            ? max(minimumPressure, measuredLocalRepairPressure)
            : measuredLocalRepairPressure
        let evidenceCount = min(32, unresolvedPredictions.count
            + (correctionNode == nil ? 0 : 1)
            + (hasTargets ? 1 : 0)
            + (derivedCalibration > 0 && ledger.lastUpdatedAt != nil ? 1 : 0))

        let trustedIngestionAt = lastSignalAt.flatMap { $0 <= now ? $0 : nil }
        let trustedRepairAt = lastRepairAt.flatMap { $0 <= now ? $0 : nil }
        let latestEvidenceAt = [trustedIngestionAt, trustedRepairAt].compactMap { $0 }.max() ?? lastEvidence
        let localQuietUntil = latestEvidenceAt?.addingTimeInterval(quietInterval) ?? now
        let localEligible = localRepairPressure >= minimumPressure && evidenceCount > 0 && hasTargets
        let localNext = localEligible ? max(now, localQuietUntil) : nil

        let nextWake = [localNext, pendingPredictionDue].compactMap { $0 }.filter { $0 > now }.min()
        return OrganismResidualRepairOpportunity(
            generatedAt: now,
            pressure: measuredPressure,
            components: components,
            fieldUncertaintyResidual: fieldUncertainty,
            evidenceCount: evidenceCount,
            chargedNodeIDs: charged.map(\.id),
            noisyEdgeIDs: noisy.map(\.id),
            quietUntil: localEligible ? localQuietUntil : nil,
            nextRepairAt: localNext,
            nextWakeAt: nextWake,
            ready: localEligible && (satisfyWait || now >= localQuietUntil)
        )
    }

}
