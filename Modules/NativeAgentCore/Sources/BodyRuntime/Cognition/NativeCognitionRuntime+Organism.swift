import Foundation
import NativeAgentShared
import MindCore
import MacNerves
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Organism.swift` | Organism signals, affect updates and debug override receipts |

extension NativeCognitionRuntime {
    func startApprovalLifecycleObservationIfNeeded() async {
        guard !isFlushedForTermination, approvalLifecycleObservationTask == nil else { return }
        let stream = await ApprovalLifecycleBus.shared.events()
        guard !isFlushedForTermination, approvalLifecycleObservationTask == nil else { return }
        approvalLifecycleObservationTask = Task { [weak self] in
            for await event in stream where event.phase == .requested || event.phase == .resolved && event.record.replacedBy == nil {
                guard !Task.isCancelled else { return }
                await self?.ingestApprovalLifecycleEvent(event)
                if event.phase == .resolved, event.record.action == CognitiveSubstrate.careLifeApprovalAction,
                   event.record.decision == "approved" {
                    await self?.applyCareLifeApproval(event.record)
                }
            }
        }
    }

    public nonisolated static func careLifeCardCareID(_ record: ApprovalRecord) -> UUID? {
        guard case .object(let payload) = record.payload, case .string(let id)? = payload["careId"] else { return nil }
        return UUID(uuidString: id)
    }

    public func applyCareLifeApproval(_ record: ApprovalRecord) async {
        guard record.decision == "approved", let id = Self.careLifeCardCareID(record) else { return }
        guard await substrateForIntegration().deepenCareToLife(id, source: "approval:\(record.id)") else { return }
        do {
            try await ApprovalInbox(root: dataRoot).annotateExecution(
                record.id, executedAction: .object(["op": .string("care_life"), "careId": .string(id.uuidString),
                                                    "applied": .bool(true)]),
                detail: "It is part of who I am now (life depth).")
        } catch {
            nativeLog("[cares] life card %@ saved but not annotated: %@", record.id, error.localizedDescription)
        }
    }

    func reconcilePendingApprovalExpectationsAtBootstrap() async {
        let inbox = ApprovalInbox(root: dataRoot)
        guard let pending = try? await inbox.list(filter: .pending) else { return }
        for record in pending {
            let source = Self.approvalLifecycleSource(for: record)
            let existing = await organismKernel.prediction(
                ofKind: .approvalResolution,
                sourceOrgan: source,
                correlationID: record.id
            )
            if existing?.status == .pending { continue }
            await ingestApprovalLifecycleEvent(
                ApprovalLifecycleEvent(phase: .requested, record: record),
                occurredAtOverride: now(),
                bootstrapIfNeeded: false
            )
        }
    }

    private func ingestApprovalLifecycleEvent(
        _ event: ApprovalLifecycleEvent,
        occurredAtOverride: Date? = nil,
        bootstrapIfNeeded: Bool = true
    ) async {
        guard !isFlushedForTermination else { return }
        let record = event.record
        let timestamp = occurredAtOverride ?? NativeTimestampFormat.parseOptionalISO8601FractionalFirst(
            event.phase == .resolved ? record.resolvedAt : record.createdAt
        ) ?? now()
        let source = Self.approvalLifecycleSource(for: record)
        let signal = SomaticSignal(
            id: UUID(),
            kind: event.phase == .requested ? .approvalRequested : .approvalResolved,
            sourceOrgan: source,
            occurredAt: timestamp,
            intensity: event.phase == .requested ? 0.45 : 0.6,
            valence: event.phase == .resolved ? 0.2 : nil,
            arousal: event.phase == .requested ? 0.4 : nil,
            metadata: [
                "predictionCorrelationId": .string(record.id),
                "approvalAction": .string(record.action),
                "approvalDecision": .string(record.decision ?? "pending"),
            ]
        )
        if bootstrapIfNeeded {
            await ingestPreparedOrganismSignal(
                signal,
                persistSynchronously: false
            )
        } else {
            await ingestPreparedOrganismSignalAfterBootstrap(
                signal,
                persistSynchronously: false
            )
        }
    }

    private nonisolated static func approvalLifecycleSource(for record: ApprovalRecord) -> String {
        "approval.\(record.action.isEmpty ? "unknown" : record.action)"
    }

    @discardableResult
    func drainFeltResolutionsIntoSubstrate(mindEpoch: UInt64? = nil) async -> Bool {
        let resolutions = await organismKernel.drainResolutionFelt()
        for felt in resolutions {
            let isRelief = felt.kind == .relief
            var metadata: [String: JSONValue] = [
                "feltValence": .double(isRelief
                    ? min(0.6, 0.2 + 0.5 * felt.magnitude)
                    : -min(0.6, 0.2 + 0.6 * felt.magnitude)),
                "feltArousal": .double(isRelief ? 0.15 : 0.45),
                "resolutionKind": .string(felt.kind.rawValue),
            ]
            if let scope = felt.semanticScope {
                var expectation: [String: JSONValue] = [
                    OrganismSemanticExpectation.sessionField: .string(scope.sessionID),
                    OrganismSemanticExpectation.turnField: .string(scope.turnID),
                ]
                if let care = felt.semanticCare {
                    expectation[OrganismSemanticExpectation.concernField] = .string("care:" + care.id.uuidString)
                }
                metadata[OrganismSemanticExpectation.mintMetadataKey] = .object(expectation)
            }
            let feltEvent = CognitiveEvent(
                id: UUID().uuidString,
                kind: .organismResolutionFelt,
                subject: CognitiveSubjectReference(
                    type: "organism_path",
                    id: "\(felt.sourceOrgan)#\(UUID().uuidString.prefix(8))",
                    label: felt.pathKind.rawValue
                ),
                sourceClass: .observed,
                occurredAt: felt.occurredAt,
                summary: isRelief
                    ? "Relief — the \(felt.sourceOrgan) path I was braced for landed fine."
                    : "Disappointment — the \(felt.sourceOrgan) path I was counting on fell through.",
                importance: 0.65,
                metadata: metadata
            )
            if await substrate.ingestResident(feltEvent, expectedEpoch: felt.semanticCare?.mindEpoch ?? mindEpoch).accepted {
                scheduleDirtyMicrocycle(
                    reason: "felt_resolution:\(felt.kind.rawValue)"
                )
            }
        }
        return !resolutions.isEmpty
    }

    public func completeDreamSignal(id: UUID, occurredAt: Date, metadata: [String: JSONValue], epoch: UInt64, parent: Turn) async throws -> Bool {
        await bootstrap()
        guard !isFlushedForTermination else {
            throw PersistenceCoreError.ioFailure("dream completion awaits the running mind")
        }
        if let bootstrapFailure { throw PersistenceCoreError.ioFailure(bootstrapFailure) }
        guard await substrate.forgettingEpochs().mind == epoch else { throw CognitiveWriteDiscarded() }
        if !(await organismKernel.isEnabled) {
            _ = await runEventDrivenReplay(
                reason: "replay_event:\(SomaticSignalKind.dreamCompleted.rawValue)", material: nil)
            return false
        }
        guard !isFlushedForTermination, !organismRestoreFailedHard, organismContinuityReadable else {
            throw PersistenceCoreError.ioFailure("dream completion awaits available body continuity")
        }
        if !(await organismKernel.hasCompletedDream(id)) {
            try Task.checkCancellation()
            let signal = SomaticSignal(id: id, kind: .dreamCompleted, sourceOrgan: "dream",
                occurredAt: occurredAt, intensity: 0.62, valence: 0.35, arousal: 0.12, metadata: metadata)
            try await settle { [self] in
                try await self.settleDreamSignal(signal, mindEpoch: epoch, parent: parent).get()
            }
        } else {
            guard await persistOrganismContinuity(reason: "dream:\(id.uuidString)") else {
                throw PersistenceCoreError.ioFailure("dream completion body claim is not durable")
            }
        }
        await rescheduleResidualRepairDeadline()
        publishRuntimeChange(reason: "somatic:dreamCompleted")
        _ = await runEventDrivenReplay(reason: "replay_event:dreamCompleted", material: nil)
        return true
    }

    private func settleDreamSignal(_ signal: SomaticSignal, mindEpoch: UInt64, parent: Turn) async -> Result<Void, PersistenceCoreError> {
        do {
            try await organismKernel.ingest(signal, movesFeelings: CognitiveSomaticSignals.movesFeelings(.dreamCompleted), parent: parent)
        } catch {
            return .failure(.ioFailure("The dream could not be felt: " + DreamPart.redact(error.localizedDescription)))
        }
        await drainFeltResolutionsIntoSubstrate(mindEpoch: mindEpoch)
        bodyReadOrder.write { cachedBodyRead = nil }
        guard await organismKernel.hasCompletedDream(signal.id),
              await persistOrganismContinuity(reason: "dream:\(signal.id.uuidString)") else {
            return .failure(.ioFailure("The dream was felt, and the body did not save it."))
        }
        return .success(())
    }

    public func ingestOrganismSignal(
        kind: SomaticSignalKind,
        sourceOrgan: String,
        intensity: Double = 0.5,
        valence: Double? = nil,
        arousal: Double? = nil,
        metadata: [String: JSONValue] = [:],
        reflectionMaterial: [String: CognitiveReflectionCause] = [:],
        reflectionEpoch: UInt64? = nil,
        persistSynchronously: Bool = true
    ) async {
        let signal = SomaticSignal(
            id: UUID(),
            kind: kind,
            sourceOrgan: sourceOrgan,
            occurredAt: now(),
            intensity: intensity,
            valence: valence,
            arousal: arousal,
            metadata: metadata
        )
        await ingestPreparedOrganismSignal(
            signal,
            reflectionMaterial: reflectionMaterial, reflectionEpoch: reflectionEpoch,
            persistSynchronously: persistSynchronously
        )
    }

    func ingestPreparedOrganismSignal(
        _ signal: SomaticSignal,
        reflectionMaterial: [String: CognitiveReflectionCause] = [:],
        reflectionEpoch: UInt64? = nil,
        persistSynchronously: Bool = true
    ) async {
        let material: ReplayReflectionMaterial?
        if signal.kind == .dreamCompleted || signal.kind == .remIntegrated {
            let epoch: UInt64
            if let reflectionEpoch { epoch = reflectionEpoch } else { epoch = await substrate.forgettingEpochs().mind }
            material = (epoch, reflectionMaterial)
        } else { material = nil }
        await bootstrap()
        await ingestPreparedOrganismSignalAfterBootstrap(signal, reflectionMaterial: material, persistSynchronously: persistSynchronously)
    }

    private func ingestPreparedOrganismSignalAfterBootstrap(
        _ signal: SomaticSignal,
        reflectionMaterial: ReplayReflectionMaterial? = nil,
        persistSynchronously: Bool
    ) async {
        let kind = signal.kind
        do {
            let changed = try await organismKernel.ingest(signal, movesFeelings: CognitiveSomaticSignals.movesFeelings(kind))
            let felt = await drainFeltResolutionsIntoSubstrate()
            if kind == .horizonRefresh, !changed, !felt, !organismSaveFailed, !sourceWakes.horizon.settling { return }
            bodyReadOrder.write { cachedBodyRead = nil }
            if persistSynchronously {
                await persistOrganismContinuity(reason: "somatic:\(kind.rawValue)")
            } else {
                scheduleOrganismContinuityPersistence(reason: "somatic:\(kind.rawValue)")
            }
            if !isAdmissionClosed, kind != .horizonRefresh { await rescheduleResidualRepairDeadline() }
            publishRuntimeChange(reason: "somatic:\(kind.rawValue)")
        } catch {
            nativeLog("[organism] %@ field repair failed: %@", kind.rawValue, DreamPart.redact(error.localizedDescription))
        }
        if !isAdmissionClosed, kind == .dreamCompleted || kind == .remIntegrated {
            let reason = "replay_event:\(kind.rawValue)"
            _ = await runEventDrivenReplay(reason: reason, material: reflectionMaterial)
        }
    }

    public func setOrganismKernelEnabled(_ enabled: Bool) async {
        await bootstrap()
        preferenceDefaults.set(enabled, forKey: Self.organismKernelEnabledKey)
        await refreshConfiguration()
        if enabled {
            await refreshOrganismBodySchema()
            await persistOrganismContinuity(reason: "enabled")
        }
        await rescheduleResidualRepairDeadline()
        publishRuntimeChange(reason: "configuration:organism")
    }

    public func setOrganismDebugBodyOverride(
        scenario rawScenario: String,
        ttlSeconds: TimeInterval = 120
    ) async throws -> (snapshot: OrganismSnapshot, debug: OrganismDebugBodyOverrideStatus) {
        let normalized = rawScenario.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let scenario = OrganismDebugBodyScenario(rawValue: normalized) else {
            throw OrganismDebugBodyOverrideError.unknownScenario(rawScenario)
        }
        let ttl = min(600, max(5, ttlSeconds))
        let override = OrganismDebugBodyOverride(
            scenario: scenario,
            expiresAt: Date().addingTimeInterval(ttl)
        )
        let snapshot = await applyOrganismDebugBodyOverride(override)
        return (snapshot, OrganismDebugBodyOverrideStatus(scenario: override.scenario, expiresAt: override.expiresAt))
    }

    public func clearOrganismDebugBodyOverride() async -> OrganismSnapshot {
        await applyOrganismDebugBodyOverride(nil)
    }

    private func applyOrganismDebugBodyOverride(_ override: OrganismDebugBodyOverride?) async -> OrganismSnapshot {
        organismDebugBodyOverride = override
        let previous = organismDebugOverrideSettled
        let settled = ScopedWaiter()
        organismDebugOverrideSettled = settled
        defer {
            if organismDebugOverrideSettled === settled { organismDebugOverrideSettled = nil }
            settled.resume()
        }
        if let previous { await Task { await previous.park() }.value }

        if let override {
            let (liveRead, fixedAt, sample) = await liveOrganismBodySample()
            let canonicalAffect = await substrate.canonicalAffectProjection(at: fixedAt)
            let simulated = Self.simulatedOrganismBodyRead(base: liveRead, scenario: override.scenario, now: fixedAt)
            let read = await organismKernel.refreshBodySchemaAndFrozenRead(simulated, sample: sample, canonicalAffect: canonicalAffect,
                                                                           fixedAt: fixedAt)
            publishRuntimeChange(reason: "organism:debug_override")
            return read.snapshot
        }
        let sample = await organismKernel.beginBodySample()
        let (pressure, fixedAt) = await resourcePressureSample()
        let phoneDelivery = await organismKernel.latestPrediction(ofKind: .phoneDelivery)
        var liveRead = await Self.makeOrganismBodyRead(
            dataRoot: dataRoot,
            mobileConfigured: await checkedPhoneNotificationConfiguration(),
            now: fixedAt,
            phoneDeliveryPrediction: phoneDelivery
        )
        liveRead.resourcePressureReading = pressure
        let read = await organismKernel.refreshBodySchemaAndFrozenRead(liveRead, sample: sample, fixedAt: fixedAt)
        publishRuntimeChange(reason: "organism:debug_override_cleared")
        return read.snapshot
    }

    public func organismSnapshot() async -> OrganismSnapshot {
        await refreshOrganismBodySchema()
        return await organismKernel.snapshot()
    }

    func syncBodyEpoch() async {
        let read = await organismKernel.epochAtRevision()
        if sourceWakes.horizon.epoch != read.epoch { sourceWakes.horizon.dirty = HorizonSource.all }
        await substrate.adoptBodyEpoch(read.epoch, revision: read.revision)
    }

    public func resetOrganismContinuityChecked() async -> OrganismContinuityApplyOutcome {
        await applyOrganismContinuityChecked(reset: true)
    }

    public func settleOrganismContinuityChecked() async -> OrganismContinuityApplyOutcome {
        await applyOrganismContinuityChecked(reset: false)
    }

    private func applyOrganismContinuityChecked(reset: Bool) async -> OrganismContinuityApplyOutcome {
        let outcome = await applyOrganismContinuity(reset: reset)
        await syncBodyEpoch()
        return outcome
    }

    private func applyOrganismContinuity(reset: Bool) async -> OrganismContinuityApplyOutcome {
        await bootstrap()
        if reset { await enterDoor() }
        defer { if reset { leaveDoor() } }
        guard let mutation = await organismKernel.beginContinuityMutation(reset: reset) else {
            return OrganismContinuityApplyOutcome(
                status: .organismDisabled,
                snapshot: await organismKernel.snapshot(),
                error: "The organism kernel is disabled."
            )
        }
        let wasRestoreFrozen = organismRestoreFailedHard
        if reset {
            organismRestoreFailedHard = false
        }
        let action = reset ? "reset" : "settle"
        guard await persistOrganismContinuity(reason: action) else {
            if reset { organismRestoreFailedHard = wasRestoreFrozen }
            let restored = await organismKernel.rollbackContinuityMutation(mutation)
            return OrganismContinuityApplyOutcome(
                status: .persistenceFailed,
                snapshot: await organismKernel.snapshot(),
                error: restored
                    ? "The \(action) was not saved; the previous organism state was restored."
                    : "The \(action) was not saved completely; newer organism events were preserved."
            )
        }
        if reset {
            lastInjectedBodyLine = nil
            lastInjectedBodyLineAt = nil
            organismRestoreFailedHard = false
        }
        let snapshot = await organismKernel.snapshot()
        publishRuntimeChange(reason: reset ? "organism:reset" : "organism:settled")
        return OrganismContinuityApplyOutcome(status: .applied, snapshot: snapshot, error: nil)
    }

    private func refreshOrganismDiurnalClockIfInvalidated() async {
        guard !isFlushedForTermination, sourceWakes.clockDirty else { return }
        sourceWakes.clockDirty = false
        let window: TurnQuietHoursWindow?
        do { window = try TurnQuietHoursWindow.checkedRead(dataRoot: dataRoot) }
        catch {
            await organismKernel.configureDiurnalClock(nil)
            return
        }
        if let window {
            await organismKernel.configureDiurnalClock(
                OrganismDiurnalClock(quietStartHour: window.startHour, quietEndHour: window.endHour)
            )
            return
        }
        await organismKernel.configureDiurnalClock(knownRhythm()?.nightCenterHour.flatMap { OrganismDiurnalClock(troughHour: $0) })
    }

    func refreshOrganismBodySchema() async {
        let (read, fixedAt, sample) = await organismBodySample()
        let canonicalAffect = await substrate.canonicalAffectProjection(at: fixedAt)
        await organismKernel.refreshBodySchema(
            read,
            sample: sample,
            canonicalAffect: canonicalAffect,
            fixedAt: fixedAt
        )
    }

    func organismBodySample() async -> (read: OrganismBodyRead, fixedAt: Date, sample: OrganismKernel.BodySample) {
        let (liveRead, fixedAt, sample) = await liveOrganismBodySample()
        if let override = organismDebugBodyOverride, override.expiresAt > fixedAt {
            return (Self.simulatedOrganismBodyRead(
                base: liveRead,
                scenario: override.scenario,
                now: fixedAt
            ), fixedAt, sample)
        }
        organismDebugBodyOverride = nil
        return (liveRead, fixedAt, sample)
    }

    private func liveOrganismBodySample() async -> (read: OrganismBodyRead, fixedAt: Date, sample: OrganismKernel.BodySample) {
        let sample = await organismKernel.beginBodySample()
        let (resourcePressure, fixedAt) = await resourcePressureSample()
        await refreshOrganismDiurnalClockIfInvalidated()
        var liveRead: OrganismBodyRead
        if let cached = cachedBodyRead, (0..<2.0).contains(fixedAt.timeIntervalSince(cached.at)) {
            liveRead = cached.read
        } else {
            liveRead = await bodyReadOrder.read({
                let phoneDelivery = await organismKernel.latestPrediction(ofKind: .phoneDelivery)
                return await Self.makeOrganismBodyRead(
                    dataRoot: dataRoot,
                    mobileConfigured: await checkedPhoneNotificationConfiguration(),
                    now: fixedAt,
                    phoneDeliveryPrediction: phoneDelivery
                )
            }, publish: { cachedBodyRead = ($0, fixedAt) })
        }
        liveRead.resourcePressureReading = resourcePressure
        if liveRead.providersAvailable == true {
            let providerEvidence = providerPathEvidence(at: fixedAt)
            liveRead.providerPathBelief = ProviderPathBeliefProjector.project(evidence: providerEvidence, now: fixedAt)
        } else {
            liveRead.providerPathBelief = nil
        }
        return (liveRead, fixedAt, sample)
    }
}
