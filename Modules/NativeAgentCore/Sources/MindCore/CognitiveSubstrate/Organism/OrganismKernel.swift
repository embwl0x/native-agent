import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `OrganismKernel.swift` | `OrganismKernel` actor; configure the body and fold caring and affect with their own receipts |

public struct OrganismDependencies: Sendable {
    public var now: @Sendable () -> Date
    public var makeUUID: @Sendable () -> UUID
    let repair: @Sendable (OrganismDreamRepair.Reading, Turn?) async throws -> OrganismDreamRepair.Plan

    package init(
        now: @escaping @Sendable () -> Date = { Date() },
        makeUUID: @escaping @Sendable () -> UUID = { UUID() },
        repair: @escaping @Sendable (OrganismDreamRepair.Reading, Turn?) async throws -> OrganismDreamRepair.Plan
    ) {
        self.now = now
        self.makeUUID = makeUUID
        self.repair = repair
    }
}

public actor OrganismKernel {
    private var mutationRevision: UInt64 = 0
    private var configuration: OrganismConfiguration { didSet { mutationRevision &+= 1 } }
    private let dependencies: OrganismDependencies
    private var body: OrganismPersistentState { didSet { mutationRevision &+= 1 } }
    private let bodySampleOrder = LatestRead()
    private var bodyContinuity = UUID()
    private static let pendingResolutionFeltCap = 8
    private var pendingResolutionFelt: [OrganismResolutionFeltEvent] = [] { didSet { mutationRevision &+= 1 } }
    private var tendernessAnchorAt: Date? { didSet { mutationRevision &+= 1 } }
    private static let minimumRuntimeDecayInterval: TimeInterval = 1

    public init(
        configuration: OrganismConfiguration = .disabled,
        dependencies: OrganismDependencies,
        chemicalState: ChemicalState = .neutral,
        bodySchema: BodySchema = .neutral,
        field: OrganismField = .empty,
        predictionLedger: OrganismPredictionLedger = .empty,
        dreamRepairState: OrganismDreamRepairState = .empty
    ) {
        self.configuration = configuration
        self.dependencies = dependencies
        self.body = OrganismPersistentState(
            savedAt: dependencies.now(), chemicalState: chemicalState,
            bodySchema: bodySchema, field: field, predictionLedger: predictionLedger,
            dreamRepairState: dreamRepairState)
    }

    public func configure(_ configuration: OrganismConfiguration) async {
        let now = dependencies.now()
        settleElapsedTime(at: now, applyingPredictionMissEffects: false)
        self.configuration = configuration
        body.savedAt = max(body.savedAt, now)
    }

    private func liveAfterTurnReaction(_ signal: SomaticSignal, correctionConfidence: Double) {
        guard signal.metadata[OrganismSemanticExpectation.reactionMetadataKey] != nil else { return }
        let before = body.predictionLedger
        var next = body
        OrganismPredictiveBody.resolveSemanticExpectations(
            signal: signal, ledger: &next.predictionLedger, chemicalState: &next.chemicalState,
            correctionConfidence: correctionConfidence)
        body = next
        recordResolutions(before: before, after: next.predictionLedger, at: dependencies.now())
    }

    private func recordResolutions(before: OrganismPredictionLedger, after: OrganismPredictionLedger, at now: Date) {
        let felt = OrganismResolutionFelt.events(before: before, after: after, at: now)
        body.predictionLedger = felt.stamped
        guard !felt.events.isEmpty else { return }
        pendingResolutionFelt.append(contentsOf: felt.events)
        if pendingResolutionFelt.count > Self.pendingResolutionFeltCap {
            pendingResolutionFelt.removeFirst(pendingResolutionFelt.count - Self.pendingResolutionFeltCap)
        }
    }

    @discardableResult
    public func ingest(_ signal: SomaticSignal, movesFeelings: Bool = true, parent: Turn? = nil) async throws -> Bool {
        guard configuration.enabled else { return false }
        if signal.kind == .dreamCompleted, body.dreamCompletions?.contains(signal.id) == true { return false }
        let ingestedAt = dependencies.now()
        let bounded = SomaticSignal(
            id: signal.id,
            kind: signal.kind,
            sourceOrgan: signal.sourceOrgan,
            occurredAt: signal.occurredAt,
            intensity: signal.intensity,
            valence: signal.valence,
            arousal: signal.arousal,
            metadata: signal.metadata,
            bounds: configuration.metadataBounds
        )
        if bounded.kind == .horizonRefresh {
            guard bounded.metadata[OrganismHorizonRegister.epochKey] == .string(String(body.epoch)) else { return false }
            let refreshed = OrganismPredictiveBody.applyingHorizonRefresh(
                signal: bounded,
                to: body.predictionLedger,
                chemicalState: body.chemicalState,
                at: ingestedAt
            )
            guard refreshed.changed || refreshed.chemicalState != body.chemicalState else { return false }
            body.predictionLedger = refreshed.ledger
            body.chemicalState = refreshed.chemicalState
            return true
        }
        settleElapsedTime(at: ingestedAt, deferringPredictionExpiry:
            OrganismPredictiveBody.resolvingPredictionIDs(signal: bounded, in: body.predictionLedger))
        func derived() -> (updated: (chemicalState: ChemicalState, bodySchema: BodySchema), ledgerBefore: OrganismPredictionLedger,
                           predicted: (ledger: OrganismPredictionLedger, chemicalState: ChemicalState), field: OrganismField) {
            let updated = OrganismChemistry.applying(
                signal: bounded,
                to: body.chemicalState,
                bodySchema: body.bodySchema,
                elapsedSinceLastSignal: body.lastSignalAt.map { max(0, ingestedAt.timeIntervalSince($0)) }
            )
            let predicted = OrganismPredictiveBody.applying(
                signal: bounded,
                to: body.predictionLedger,
                chemicalState: updated.chemicalState
            )
            return (updated, body.predictionLedger, predicted, OrganismPlasticity.applying(
                signal: bounded, chemicalState: predicted.chemicalState, bodySchema: updated.bodySchema, to: body.field
            ))
        }
        var (updated, ledgerBefore, predicted, field) = derived()
        var repaired: OrganismDreamRepair.Plan?
        var commitAt = ingestedAt
        if bounded.kind == .dreamCompleted || bounded.kind == .remIntegrated {
            let epoch = body.epoch
            while true {
                let generation = body.field.mutationGeneration
                let receiptID = body.dreamRepairState.lastReceipt?.id
                let plan = try await dependencies.repair(.init(field: field), parent)
                try Task.checkCancellation()
                guard configuration.enabled else { return false }
                guard body.epoch == epoch else {
                    throw PartCallError(code: "field_changed", message: "The body epoch changed during field repair.")
                }
                if signal.kind == .dreamCompleted, body.dreamCompletions?.contains(signal.id) == true { return false }
                commitAt = max(ingestedAt, dependencies.now())
                settleElapsedTime(at: commitAt, deferringPredictionExpiry:
                    OrganismPredictiveBody.resolvingPredictionIDs(signal: bounded, in: body.predictionLedger))
                (updated, ledgerBefore, predicted, field) = derived()
                if body.field.mutationGeneration == generation, body.dreamRepairState.lastReceipt?.id == receiptID {
                    repaired = plan
                    break
                }
            }
        }
        recordResolutions(before: ledgerBefore, after: predicted.ledger, at: ingestedAt)
        if movesFeelings { body.chemicalState = predicted.chemicalState }
        body.bodySchema = updated.bodySchema
        body.field = field
        if let repaired {
            let applied = repaired.apply(to: &body.field)
            OrganismDreamRepair.record(applied, into: &body, at: commitAt, signal: bounded, makeUUID: dependencies.makeUUID)
            body.wakefulnessFatigue = 0
            if bounded.kind == .dreamCompleted {
                if body.dreamCompletions == nil { body.dreamCompletions = [] }
                body.dreamCompletions?.insert(bounded.id)
            }
        }
        body.signalCount = min(body.signalCount, Int.max - 1) + 1
        body.lastSignalAt = max(body.lastSignalAt ?? .distantPast, ingestedAt)
        return true
    }

    package struct BodySample: Sendable {
        fileprivate let ticket: LatestRead.Ticket
        fileprivate let continuity: UUID
        fileprivate let state: OrganismPersistentState
        fileprivate let tendernessAnchorAt: Date?
    }

    package func beginBodySample() -> BodySample {
        BodySample(ticket: bodySampleOrder.begin(), continuity: bodyContinuity, state: body, tendernessAnchorAt: tendernessAnchorAt)
    }

    package func refreshBodySchema(
        _ read: OrganismBodyRead,
        sample: BodySample,
        canonicalAffect: OrganismLifeReading? = nil,
        fixedAt: Date
    ) {
        _ = publishBodySample(read, ticket: sample.ticket, canonicalAffect: canonicalAffect, at: fixedAt)
    }

    package func refreshBodySchemaAndFrozenRead(
        _ read: OrganismBodyRead,
        sample: BodySample,
        canonicalAffect: OrganismLifeReading? = nil,
        fixedAt: Date
    ) -> OrganismFrozenRead {
        let published = publishBodySample(read, ticket: sample.ticket, canonicalAffect: canonicalAffect, at: fixedAt)
        if published || !configuration.enabled || sample.continuity != bodyContinuity { return frozenRead(at: fixedAt) }
        var sampled = sample.state.decayed(at: fixedAt, settleBodySchema: false)
        Self.applyBodySample(read, canonicalAffect: canonicalAffect, at: fixedAt, to: &sampled, tendernessAnchorAt: sample.tendernessAnchorAt)
        return renderRead(from: sampled, at: fixedAt)
    }

    private func publishBodySample(
        _ read: OrganismBodyRead,
        ticket: LatestRead.Ticket,
        canonicalAffect: OrganismLifeReading?,
        at observedAt: Date
    ) -> Bool {
        defer { bodySampleOrder.retire(ticket) }
        guard configuration.enabled else { return false }
        var published = false
        bodySampleOrder.publish(ticket) {
            settleElapsedTime(at: observedAt)
            let anchor = tendernessAnchorAt
            Self.applyBodySample(read, canonicalAffect: canonicalAffect, at: observedAt, to: &body, tendernessAnchorAt: anchor)
            if canonicalAffect != nil { tendernessAnchorAt = max(anchor ?? observedAt, observedAt) }
            published = true
        }
        return published
    }

    private static func applyBodySample(
        _ read: OrganismBodyRead,
        canonicalAffect: OrganismLifeReading?,
        at observedAt: Date,
        to body: inout OrganismPersistentState,
        tendernessAnchorAt: Date?
    ) {
        body.bodySchema = OrganismBodySchemaSampler.bodySchema(
            from: read,
            previous: body.bodySchema,
            now: observedAt
        )
        if let canonicalAffect {
            let affect = canonicalAffect.affect
            body.chemicalState.warmth = affect.socialWarmth.clampedSigned()
            body.chemicalState.urgency = affect.taskPressure.clamped01()
            body.chemicalState.vigilance = max(
                body.chemicalState.vigilance, max(affect.uncertainty, canonicalAffect.careTension)
            ).clamped01()
            body.chemicalState.novelty = canonicalAffect.novelty
            body.chemicalState.curiosity = canonicalAffect.novelty
            body.chemicalState.coherence = (
                ChemicalState.neutral.coherence + 0.15 * canonicalAffect.careValence - 0.25 * affect.uncertainty
            ).clamped01()
            body.bodySchema.handPain = canonicalAffect.handPain
            body.chemicalState.tenderness = OrganismChemistry.tenderness(
                body.chemicalState.tenderness,
                underCanonicalWarmth: body.chemicalState.warmth,
                elapsed: tendernessAnchorAt.map {
                    max(0, observedAt.timeIntervalSince($0))
                } ?? 0
            )
        }
    }

    public func projection() async -> OrganismReadout {
        let now = settleForRead()
        return projection(from: body, at: now)
    }

    private func projection(from state: OrganismPersistentState, at now: Date) -> OrganismReadout {
        guard configuration.enabled else { return OrganismReadout(generatedAt: now) }
        var bodySchema = state.bodySchema
        bodySchema.notificationPathHealthy = bodySchema.notificationDeliveryBelief?.pathHealthy(at: now)
        let anticipated = OrganismProspectiveAffect.modulate(
            state.chemicalState,
            ledger: state.predictionLedger,
            at: now
        )
        let daily = OrganismCircadian.modulate(
            anticipated.state,
            at: now,
            clock: configuration.diurnalClock
        )
        return OrganismChemistry.projection(
            at: now,
            chemicalState: daily.state,
            bodySchema: bodySchema,
            diurnal: daily.read,
            tenderNamed: state.caringEncounter.lastCaringTurnAt.map {
                (0..<OrganismChemistry.tenderNamedWindow).contains(now.timeIntervalSince($0))
            } ?? false,
            prospect: anticipated.prospect
        )
    }

    public func configureDiurnalClock(_ clock: OrganismDiurnalClock?) {
        configuration.diurnalClock = clock
    }

    public func latestPrediction(ofKind kind: OrganismPredictionKind, includingPeerWaits: Bool = true) -> OrganismPrediction? {
        guard configuration.enabled else { return nil }
        return body.predictionLedger.predictions.values
            .filter { $0.kind == kind && (includingPeerWaits || $0.horizon?.peerJobID == nil) }
            .max { lhs, rhs in
                if lhs.lastUpdatedAt != rhs.lastUpdatedAt {
                    return lhs.lastUpdatedAt < rhs.lastUpdatedAt
                }
                return lhs.id < rhs.id
            }
    }

    public func prediction(
        ofKind kind: OrganismPredictionKind,
        sourceOrgan: String,
        correlationID: String
    ) -> OrganismPrediction? {
        guard configuration.enabled else { return nil }
        let id = OrganismPredictiveBody.predictionID(
            kind: kind,
            sourceOrgan: sourceOrgan,
            correlationID: correlationID
        )
        return body.predictionLedger.predictions[id]
    }

    public func residualRepairOpportunity() async -> OrganismResidualRepairOpportunity {
        guard configuration.enabled else { return .empty(at: dependencies.now()) }
        let now = dependencies.now()
        settleElapsedTime(at: now)
        return currentResidualRepairOpportunity(at: now)
    }

    public enum ResidualRepair: Sendable {
        case notDue, unapplied, applied(OrganismDreamRepairReceipt)
    }

    @discardableResult
    public func runResidualRepairIfDue(satisfyWait: Bool = false, parent: Turn? = nil,
        isAdmitted: @Sendable () async -> Bool) async throws -> ResidualRepair {
        guard configuration.enabled else { return .notDue }
        var deferred: ResidualRepair = .notDue
        let epoch = body.epoch
        while true {
            guard await isAdmitted(), configuration.enabled, body.epoch == epoch else { return deferred }
            try Task.checkCancellation()
            let now = dependencies.now()
            settleElapsedTime(at: now)
            let opportunity = currentResidualRepairOpportunity(at: now, satisfyWait: satisfyWait)
            guard opportunity.ready else { return deferred }
            deferred = .unapplied
            let generation = body.field.mutationGeneration
            let lastReceiptID = body.dreamRepairState.lastReceipt?.id
            let plan = try await dependencies.repair(.init(field: body.field, opportunity: opportunity), parent)
            try Task.checkCancellation()
            let admitted = await isAdmitted()
            try Task.checkCancellation()
            guard admitted else {
                throw PartCallError(code: "field_changed", message: "Residual repair's admission changed while its part was deciding.")
            }
            guard configuration.enabled, body.epoch == epoch else { return .unapplied }
            guard body.field.mutationGeneration == generation,
                  body.dreamRepairState.lastReceipt?.id == lastReceiptID else { continue }
            let commitAt = max(now, dependencies.now())
            settleElapsedTime(at: commitAt)
            let current = currentResidualRepairOpportunity(at: commitAt, satisfyWait: satisfyWait)
            guard current.ready else { return .unapplied }
            var field = body.field
            let applied = plan.apply(to: &field, within: current)
            guard !applied.operations.isEmpty else { return .unapplied }
            body.field = field
            return .applied(OrganismDreamRepair.record(applied, into: &body, at: commitAt,
                residualEvidenceCount: current.evidenceCount, makeUUID: dependencies.makeUUID))
        }
    }

    public func drainResolutionFelt() -> [OrganismResolutionFeltEvent] {
        guard !pendingResolutionFelt.isEmpty else { return [] }
        let drained = pendingResolutionFelt
        pendingResolutionFelt.removeAll()
        return drained
    }

    @discardableResult
    private func settleForRead() -> Date {
        let now = dependencies.now()
        if configuration.enabled { settleElapsedTime(at: now) }
        return now
    }

    package var isEnabled: Bool {
        settleForRead()
        return configuration.enabled
    }

    package var tenderness: Double {
        isEnabled ? body.chemicalState.tenderness : ChemicalState.neutral.tenderness
    }

    package var repairReceiptCount: Int {
        guard isEnabled, body.dreamRepairState.lastReceipt != nil else { return 0 }
        return max(0, body.dreamRepairState.receiptCount)
    }

    public func snapshot() async -> OrganismSnapshot {
        let now = settleForRead()
        return snapshot(from: body, at: now, projection: projection(from: body, at: now))
    }

    public func frozenRead(at fixedAt: Date) -> OrganismFrozenRead {
        let raw = body
        let frozen = configuration.enabled
            ? raw.decayed(at: fixedAt, settleBodySchema: false)
            : raw
        return renderRead(from: frozen, at: fixedAt)
    }

    private func renderRead(from state: OrganismPersistentState, at fixedAt: Date) -> OrganismFrozenRead {
        let projection = self.projection(from: state, at: fixedAt)
        let snapshot = self.snapshot(from: state, at: fixedAt, projection: projection)
        return OrganismFrozenRead(
            fixedAt: fixedAt,
            snapshot: snapshot,
            projection: projection,
            posture: OrganismBehaviorPosture.from(snapshot: snapshot),
            toward: configuration.enabled ? OrganismHorizonRegister.toward(in: state.predictionLedger, at: fixedAt) : nil
        )
    }

    private func snapshot(from state: OrganismPersistentState, at fixedAt: Date, projection: OrganismReadout) -> OrganismSnapshot {
        let enabled = configuration.enabled
        return OrganismSnapshot(
            generatedAt: fixedAt,
            enabled: enabled,
            chemicalState: enabled ? state.chemicalState : .neutral,
            bodySchema: projection.bodySchema,
            fieldSummary: enabled ? state.field.summary() : .empty,
            predictionSummary: enabled ? state.predictionLedger.summary() : .empty,
            dreamRepairSummary: enabled ? state.dreamRepairState.summary() : .empty,
            residualRepairOpportunity: enabled ? OrganismResidualRepair.opportunity(
                ledger: state.predictionLedger,
                field: state.field,
                repairState: state.dreamRepairState,
                lastSignalAt: state.lastSignalAt,
                at: fixedAt
            ) : .empty(at: fixedAt),
            capabilityBeliefs: enabled ? OrganismCapabilitySelfModel.beliefs(ledger: state.predictionLedger, at: fixedAt) : [],
            projectedBodyLine: projection.bodyLine,
            signalCount: enabled ? state.signalCount : 0,
            lastSignalAt: enabled ? state.lastSignalAt : nil
        )
    }

    package func horizonReading() -> (epoch: UInt64, predictionLedger: OrganismPredictionLedger, pending: Bool)? {
        guard let state = exportPersistentState() else { return nil }
        return (state.epoch, state.predictionLedger, !pendingResolutionFelt.isEmpty)
    }

    public func exportPersistentState() -> OrganismPersistentState? {
        guard configuration.enabled else { return nil }
        let now = dependencies.now()
        settleElapsedTime(at: now)
        return body
    }

    public func exportContinuity() -> OrganismPersistentState {
        if configuration.enabled { settleElapsedTime(at: dependencies.now()) }
        return body
    }

    public func hasCompletedDream(_ id: UUID) -> Bool {
        body.dreamCompletions?.contains(id) == true
    }

    public func epochAtRevision() -> (epoch: UInt64, revision: UInt64) {
        (body.epoch, mutationRevision)
    }

    public func restorePersistentState(_ state: OrganismPersistentState) {
        let now = dependencies.now()
        var restored = state.decayed(at: now, fatigueDecayLimit: OrganismPersistentState.maximumDecayHours * 3_600)
        restored.schemaVersion = 1
        restored.savedAt = max(now, state.savedAt)
        bodySampleOrder.write {
            body = restored
            bodyContinuity = UUID()
            tendernessAnchorAt = nil
            pendingResolutionFelt.removeAll()
        }
    }

    public func settleContinuity() {
        guard configuration.enabled else { return }
        let now = dependencies.now()
        settleElapsedTime(at: now)
        body.wakefulnessFatigue = OrganismChemistry.relaxedFatigue(body.wakefulnessFatigue, elapsed: 6 * 3_600)
        body.chemicalState = OrganismPersistentState.decayedChemistry(
            body.chemicalState, hours: 6, tendernessHours: 6, fatigueElapsed: 6 * 3_600)
        body.savedAt = now
    }

    public func clearTransientState() {
        bodySampleOrder.write {
            let (caringLived, reactionLived, dreamCompletions) = (body.caringLived, body.reactionLived, body.dreamCompletions)
            body = OrganismPersistentState(savedAt: dependencies.now(), epoch: body.epoch &+ 1)
            body.caringLived = caringLived
            body.reactionLived = reactionLived
            body.dreamCompletions = dreamCompletions
            bodyContinuity = UUID()
            tendernessAnchorAt = nil
            pendingResolutionFelt.removeAll()
        }
    }

    public struct ContinuityMutation: Sendable {
        fileprivate let before: OrganismPersistentState
        fileprivate let tendernessAnchorAt: Date?
        fileprivate let pending: [OrganismResolutionFeltEvent]
        fileprivate let revision: UInt64
    }

    public func beginContinuityMutation(reset: Bool) -> ContinuityMutation? {
        guard let before = exportPersistentState() else { return nil }
        let anchor = tendernessAnchorAt, pending = pendingResolutionFelt
        if reset { clearTransientState() } else { settleContinuity() }
        return ContinuityMutation(before: before, tendernessAnchorAt: anchor, pending: pending, revision: mutationRevision)
    }

    public func rollbackContinuityMutation(_ mutation: ContinuityMutation) -> Bool {
        guard mutationRevision == mutation.revision else { return false }
        restorePersistentState(mutation.before)
        tendernessAnchorAt = mutation.tendernessAnchorAt
        pendingResolutionFelt = mutation.pending
        return true
    }

    public func foldTurn(_ fold: OrganismTurnFold) -> OrganismTurnFoldOutcome {
        guard configuration.enabled else { return .refused }
        guard fold.epoch == body.epoch else { return .forgotten }
        let stamp = fold.stamp
        let dose = stamp.applied(legacy: body.caringLived, receipts: body.caringFoldReceipts) ? nil : fold.caring
        let reaction = stamp.applied(legacy: body.reactionLived, receipts: body.reactionFoldReceipts) ? nil : fold.reaction
        guard dose != nil || reaction != nil else { return .alreadyLived }
        settleElapsedTime(at: dependencies.now())
        var caring: OrganismCaringEventOutcome?
        if let reading = dose {
            let opens = body.caringEncounter.opensNewEncounter(at: reading.at, window: fold.caringWindow)
            body.caringEncounter.extend(to: reading.at)
            if opens {
                body.chemicalState.tenderness = OrganismChemistry.dosedByCaringEvent(body.chemicalState.tenderness)
                noteRecentDose(CaringAppraisalRequest.RecentEncounter(
                    kind: reading.kind, at: reading.at, why: fold.caringWhy))
                caring = .dosed
            } else {
                caring = .coalesced
            }
            if stamp.pending == nil { body.caringLived = stamp.sequence }
            else { body.caringFoldReceipts = stamp.recording(in: body.caringFoldReceipts) }
        }
        if let reaction {
            liveAfterTurnReaction(reaction, correctionConfidence: fold.correctionConfidence)
            if stamp.pending == nil { body.reactionLived = stamp.sequence }
            else { body.reactionFoldReceipts = stamp.recording(in: body.reactionFoldReceipts) }
        }
        return .lived(caring: caring)
    }

    public func recentDoses() -> [CaringAppraisalRequest.RecentEncounter] {
        body.caringEncounter.recentDoses ?? []
    }

    private func noteRecentDose(_ dose: CaringAppraisalRequest.RecentEncounter) {
        var doses = body.caringEncounter.recentDoses ?? []
        doses.append(dose)
        let horizon = dose.at.addingTimeInterval(-OrganismCaringEvent.relayEncounterWindow)
        doses.removeAll { $0.at < horizon }
        if doses.count > OrganismCaringEvent.recentDoseCap { doses.removeFirst(doses.count - OrganismCaringEvent.recentDoseCap) }
        body.caringEncounter.recentDoses = doses
    }

    public func admitHumanCause(
        curiosity: Double = 0, coherence: Double = 0, agency: Double = 0, confidence: Double = 0
    ) {
        guard configuration.enabled else { return }
        settleElapsedTime(at: dependencies.now())
        body.chemicalState.curiosity = OrganismChemistry.raise(body.chemicalState.curiosity, by: curiosity)
        body.chemicalState.coherence = OrganismChemistry.raise(body.chemicalState.coherence, by: coherence)
        body.chemicalState.agency = OrganismChemistry.raise(body.chemicalState.agency, by: agency)
        body.chemicalState.confidence = OrganismChemistry.raise(body.chemicalState.confidence, by: confidence)
    }

    private func settleElapsedTime(
        at now: Date,
        deferringPredictionExpiry deferredIDs: Set<String> = [],
        applyingPredictionMissEffects: Bool = true
    ) {
        let elapsed = now.timeIntervalSince(body.savedAt)
        guard elapsed >= Self.minimumRuntimeDecayInterval else { return }
        var next = body.decayed(at: now, settleBodySchema: false,
                               deferringPredictionExpiry: deferredIDs, applyingPredictionMissEffects: applyingPredictionMissEffects)
        let awake = OrganismChemistry.wakefulness(body.wakefulnessFatigue, elapsed: elapsed)
        next.chemicalState.fatigue = (next.chemicalState.fatigue + awake.gain).clamped01()
        next.wakefulnessFatigue = awake.share
        body = next
    }

    private func currentResidualRepairOpportunity(at now: Date, satisfyWait: Bool = false) -> OrganismResidualRepairOpportunity {
        OrganismResidualRepair.opportunity(
            ledger: body.predictionLedger,
            field: body.field,
            repairState: body.dreamRepairState,
            lastSignalAt: body.lastSignalAt,
            at: now,
            satisfyWait: satisfyWait
        )
    }
}
