import Foundation
// Blueprint: | `OrganismPersistentState.swift` | `OrganismPersistentState`: checked identity, body continuity and restore decay |

public struct OrganismPersistentState: Codable, Sendable, Equatable {
    static let maximumDecayHours: Double = 72
    private static let maximumPersistedNodes = 96
    private static let maximumPersistedEdges = 192

    public var schemaVersion: Int
    public var savedAt: Date
    public var chemicalState: ChemicalState
    var wakefulnessFatigue: Double = 0
    public var bodySchema: BodySchema
    public var field: OrganismField
    public var predictionLedger: OrganismPredictionLedger
    public var dreamRepairState: OrganismDreamRepairState
    public var signalCount: Int
    public var lastSignalAt: Date?
    public var caringEncounter: OrganismCaringEvent.Encounter
    public var epoch: UInt64
    var caringLived: UInt64
    var reactionLived: UInt64
    var caringFoldReceipts: Set<UInt64>? = nil
    var reactionFoldReceipts: Set<UInt64>? = nil
    public var dreamCompletions: Set<UUID>?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, savedAt, chemicalState, bodySchema, field
        case predictionLedger, dreamRepairState, signalCount, lastSignalAt
        case caringEncounter, epoch, lived, caringLived, reactionLived, dreamCompletions, wakefulnessFatigue
        case caringFoldReceipts, reactionFoldReceipts
    }

    package static func decodeContinuity(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: container,
                debugDescription: "Only the current organism state schema is supported")
        }
        savedAt = try container.decode(Date.self, forKey: .savedAt)
        chemicalState = try container.decode(ChemicalState.self, forKey: .chemicalState)
        wakefulnessFatigue = container.contains(.wakefulnessFatigue)
            ? try container.decode(Double.self, forKey: .wakefulnessFatigue)
            : 0
        guard (0...OrganismChemistry.wakefulnessShareCap).contains(wakefulnessFatigue) else {
            throw DecodingError.dataCorruptedError(forKey: .wakefulnessFatigue, in: container,
                debugDescription: "Wakefulness fatigue must be within its share cap")
        }
        guard (-1...1).contains(chemicalState.warmth) else {
            throw DecodingError.dataCorruptedError(forKey: .chemicalState, in: container,
                debugDescription: "Warmth must be in -1...1")
        }
        bodySchema = try container.decode(BodySchema.self, forKey: .bodySchema)
        field = try container.decode(OrganismField.self, forKey: .field)
        predictionLedger = try container.decode(OrganismPredictionLedger.self, forKey: .predictionLedger)
        dreamRepairState = try container.decode(OrganismDreamRepairState.self, forKey: .dreamRepairState)
        signalCount = try container.decode(Int.self, forKey: .signalCount)
        lastSignalAt = try container.decodeIfPresent(Date.self, forKey: .lastSignalAt)
        caringEncounter = try container.decode(OrganismCaringEvent.Encounter.self, forKey: .caringEncounter)
        epoch = try container.decode(UInt64.self, forKey: .epoch)
        caringLived = try (container.decodeIfPresent(UInt64.self, forKey: .caringLived) ?? container.decode(UInt64.self, forKey: .lived))
        reactionLived = try (container.decodeIfPresent(UInt64.self, forKey: .reactionLived) ?? container.decode(UInt64.self, forKey: .lived))
        caringFoldReceipts = try container.decodeIfPresent(Set<UInt64>.self, forKey: .caringFoldReceipts)
        reactionFoldReceipts = try container.decodeIfPresent(Set<UInt64>.self, forKey: .reactionFoldReceipts)
        dreamCompletions = try container.decodeIfPresent(Set<UUID>.self, forKey: .dreamCompletions)

        if let mismatchedIDField {
            throw DecodingError.dataCorruptedError(forKey: mismatchedIDField, in: container,
                debugDescription: "Organism dictionary keys must match embedded IDs")
        }
    }

    private var mismatchedIDField: CodingKeys? {
        if !field.nodes.allSatisfy({ $0.key == $0.value.id }) || !field.edges.allSatisfy({ $0.key == $0.value.id }) {
            return .field
        }
        if !predictionLedger.predictions.allSatisfy({ $0.key == $0.value.id }) { return .predictionLedger }
        return nil
    }

    public func encode(to encoder: Encoder) throws {
        guard schemaVersion == 1 else {
            throw EncodingError.invalidValue(schemaVersion, .init(codingPath: encoder.codingPath + [CodingKeys.schemaVersion],
                debugDescription: "Only the current organism state schema is supported"))
        }
        if let mismatchedIDField {
            throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath + [mismatchedIDField],
                debugDescription: "Organism dictionary keys must match embedded IDs"))
        }
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(schemaVersion, forKey: .schemaVersion)
        try fields.encode(savedAt, forKey: .savedAt)
        try fields.encode(chemicalState, forKey: .chemicalState)
        try fields.encode(wakefulnessFatigue, forKey: .wakefulnessFatigue)
        try fields.encode(bodySchema, forKey: .bodySchema)
        try fields.encode(field, forKey: .field)
        try fields.encode(predictionLedger, forKey: .predictionLedger)
        try fields.encode(dreamRepairState, forKey: .dreamRepairState)
        try fields.encode(signalCount, forKey: .signalCount)
        try fields.encodeIfPresent(lastSignalAt, forKey: .lastSignalAt)
        try fields.encode(caringEncounter, forKey: .caringEncounter)
        try fields.encode(epoch, forKey: .epoch)
        try fields.encode(caringLived, forKey: .caringLived)
        try fields.encode(reactionLived, forKey: .reactionLived)
        try fields.encodeIfPresent(caringFoldReceipts?.sorted(), forKey: .caringFoldReceipts)
        try fields.encodeIfPresent(reactionFoldReceipts?.sorted(), forKey: .reactionFoldReceipts)
        try fields.encodeIfPresent(dreamCompletions?.sorted { $0.uuidString < $1.uuidString }, forKey: .dreamCompletions)
    }

    public init(
        schemaVersion: Int = 1,
        savedAt: Date,
        chemicalState: ChemicalState = .neutral,
        bodySchema: BodySchema = .neutral,
        field: OrganismField = .empty,
        predictionLedger: OrganismPredictionLedger = .empty,
        dreamRepairState: OrganismDreamRepairState = .empty,
        signalCount: Int = 0,
        lastSignalAt: Date? = nil,
        caringEncounter: OrganismCaringEvent.Encounter = .empty,
        epoch: UInt64 = 0,
        dreamCompletions: Set<UUID>? = nil
    ) {
        self.schemaVersion = max(1, schemaVersion)
        self.savedAt = savedAt
        self.chemicalState = chemicalState
        self.bodySchema = bodySchema
        self.field = field
        self.predictionLedger = predictionLedger
        self.dreamRepairState = dreamRepairState
        self.signalCount = max(0, signalCount)
        self.lastSignalAt = lastSignalAt
        self.caringEncounter = caringEncounter
        self.epoch = epoch
        self.caringLived = 0
        self.reactionLived = 0
        self.dreamCompletions = dreamCompletions
    }

    public func decayed(
        at now: Date,
        settleBodySchema: Bool = true,
        fatigueDecayLimit: TimeInterval = .infinity,
        deferringPredictionExpiry deferredIDs: Set<String> = [],
        applyingPredictionMissEffects: Bool = false
    ) -> OrganismPersistentState {
        let elapsedHours = max(0, now.timeIntervalSince(savedAt) / 3_600)
        guard elapsedHours > 0 else { return self }
        let boundedHours = min(elapsedHours, Self.maximumDecayHours)

        var next = self
        next.savedAt = now
        let fatigueElapsed = min(now.timeIntervalSince(savedAt), fatigueDecayLimit)
        next.chemicalState = Self.decayedChemistry(
            chemicalState, hours: boundedHours, tendernessHours: elapsedHours,
            fatigueElapsed: fatigueElapsed)
        next.wakefulnessFatigue = OrganismChemistry.relaxedFatigue(wakefulnessFatigue, elapsed: fatigueElapsed)
        next.bodySchema = settleBodySchema ? settledBodySchema(bodySchema) : bodySchema
        next.field = decayedField(field, hours: boundedHours)
        var chemistry = next.chemicalState
        next.predictionLedger = decayedPredictions(
            predictionLedger, now: now, hours: boundedHours,
            evidenceHours: elapsedHours, deferredIDs: deferredIDs,
            chemicalState: &chemistry, applyingMissEffects: applyingPredictionMissEffects)
        next.chemicalState = chemistry
        next.signalCount = max(0, signalCount)
        return next
    }

    static func decayedChemistry(
        _ state: ChemicalState, hours: Double, tendernessHours: Double, fatigueElapsed: TimeInterval
    ) -> ChemicalState {
        let quick = pow(0.78, hours)
        let slow = pow(0.92, hours)
        let neutral = ChemicalState.neutral
        func towardZero(_ value: Double, factor: Double = quick) -> Double {
            (value * factor).clamped01()
        }
        func towardNeutral(_ value: Double, neutral neutralValue: Double, factor: Double = slow) -> Double {
            (neutralValue + ((value - neutralValue) * factor)).clamped01()
        }
        return ChemicalState(
            warmth: state.warmth * slow,
            vigilance: towardZero(state.vigilance),
            curiosity: towardZero(state.curiosity, factor: slow),
            fatigue: OrganismChemistry.relaxedFatigue(state.fatigue, elapsed: fatigueElapsed),
            coherence: towardNeutral(state.coherence, neutral: neutral.coherence),
            agency: towardZero(state.agency, factor: slow),
            tenderness: towardZero(
                state.tenderness,
                factor: pow(0.5, tendernessHours / (OrganismChemistry.tendernessHalfLife / 3_600))
            ),
            confidence: towardNeutral(state.confidence, neutral: neutral.confidence),
            novelty: towardZero(state.novelty),
            urgency: towardZero(state.urgency)
        )
    }

    private func settledBodySchema(_ body: BodySchema) -> BodySchema {
        var next = body
        next.resourcePressure = .nominal
        return next
    }

    private func decayedField(
        _ field: OrganismField,
        hours: Double
    ) -> OrganismField {
        let activationFactor = pow(0.82, hours)
        let chargeFactor = pow(0.90, hours)
        let eligibilityFactor = pow(0.65, hours)
        var next = field
        next.nodes = field.nodes.mapValues { node in
            var copy = node
            copy.activation = OrganismNode.clamp01(copy.activation * activationFactor)
            copy.charge = OrganismNode.clamp01(copy.charge * chargeFactor)
            return copy
        }
        next.edges = field.edges.mapValues { edge in
            var copy = edge
            copy.eligibility = OrganismNode.clamp01(copy.eligibility * eligibilityFactor)
            copy.uncertainty = OrganismNode.clamp01(copy.uncertainty + (0.01 * min(hours, 12)))
            return copy
        }
        next.nodes = Dictionary(next.nodes.values
            .sorted {
                if $0.activation != $1.activation { return $0.activation > $1.activation }
                if $0.charge != $1.charge { return $0.charge > $1.charge }
                return $0.id < $1.id
            }
            .prefix(Self.maximumPersistedNodes)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keptNodeIDs = Set(next.nodes.keys)
        next.edges = Dictionary(next.edges.values
            .filter { keptNodeIDs.contains($0.sourceID) && keptNodeIDs.contains($0.targetID) }
            .sorted {
                if $0.weight != $1.weight { return $0.weight > $1.weight }
                if $0.eligibility != $1.eligibility { return $0.eligibility > $1.eligibility }
                return $0.id < $1.id
            }
            .prefix(Self.maximumPersistedEdges)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return next
    }

    private func decayedPredictions(
        _ ledger: OrganismPredictionLedger,
        now: Date,
        hours: Double,
        evidenceHours: Double,
        deferredIDs: Set<String>,
        chemicalState: inout ChemicalState,
        applyingMissEffects: Bool
    ) -> OrganismPredictionLedger {
        var next = ledger
        next.peripheralUncertainty = OrganismBodyConfidence.clamp(next.peripheralUncertainty * pow(0.84, hours))
        next.strategyCaution = OrganismBodyConfidence.clamp(next.strategyCaution * pow(0.82, hours))
        next.outcomeCountsByKind = forgottenOutcomeCounts(next.outcomeCountsByKind, hours: evidenceHours)
        OrganismPredictiveBody.expireOverdue(
            at: now, ledger: &next, chemicalState: &chemicalState,
            deferring: deferredIDs, applyingMissEffects: applyingMissEffects)
        let decayed = next.predictions.values.map { prediction -> OrganismPrediction in
            if prediction.status == .expired, ledger.predictions[prediction.id]?.status == .pending {
                return prediction
            }
            var copy = prediction
            copy.uncertainty = OrganismBodyConfidence.clamp(copy.uncertainty * pow(0.94, hours))
            return copy
        }
        next.predictions = Dictionary(OrganismPredictionRetention
            .bounded(decayed)
            .map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        next.lastUpdatedAt = now
        return next
    }

    private func forgottenOutcomeCounts(
        _ counts: [String: OrganismPredictionOutcomeCounts],
        hours: Double
    ) -> [String: OrganismPredictionOutcomeCounts] {
        let halfLifeHours = OrganismCapabilitySelfModel.evidenceHalfLife / 3_600
        guard hours > 0, halfLifeHours > 0 else { return counts }
        let factor = pow(0.5, hours / halfLifeHours)
        return counts.mapValues { count in
            var next = count
            let weights = count.weights
            next.weights = OrganismPredictionOutcomeWeights(
                satisfied: weights.satisfied * factor,
                violated: weights.violated * factor,
                expired: weights.expired * factor
            )
            return next
        }
    }
}
