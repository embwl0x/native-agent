import Foundation
import NativeAgentShared
import MindCore
import MacNerves
import SenseCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Organism.swift` | Admit organism signals and affect updates |

extension NativeCognitionRuntime {
    func startApprovalLifecycleObservationIfNeeded() async {
        guard !isFlushedForTermination, approvalLifecycleObservationTask == nil else { return }
        let stream = await ApprovalLifecycleBus.shared.events()
        guard !isFlushedForTermination, approvalLifecycleObservationTask == nil else { return }
        approvalLifecycleObservationTask = Task { [weak self] in
            for await event in stream where event.phase == .requested || event.phase == .resolved {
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

    /// Save an already-life retry before acknowledging approval so live and nightly recovery paths share durable proof.
    public func applyCareLifeApproval(_ record: ApprovalRecord) async {
        guard record.decision == "approved", let id = Self.careLifeCardCareID(record) else { return }
        guard await substrateForIntegration().deepenCareToLife(id, source: "approval:\(record.id)") else { return }
        do {
            try await SwiftNativeApprovalInbox(root: dataRoot).annotateExecution(
                record.id, executedAction: .object(["op": .string("care_life"), "careId": .string(id.uuidString),
                                                    "applied": .bool(true)]),
                detail: "It is part of who I am now (life depth).")
        } catch {
            nativeLog("[cares] life card %@ saved but not annotated: %@", record.id, error.localizedDescription)
        }
    }

    /// Restore only pending expectations; replaying terminal decisions would create fresh relief.
    /// Preserve correlation across restart and ignore duplicate timestamps.
    func reconcilePendingApprovalExpectationsAtBootstrap() async {
        let inbox = SwiftNativeApprovalInbox(root: dataRoot)
        guard let pending = try? await inbox.list(filter: .pending) else { return }
        for record in pending {
            let source = Self.approvalLifecycleSource(for: record)
            let existing = await organismKernel.prediction(
                ofKind: .approvalResolution,
                sourceOrgan: source,
                correlationID: record.id
            )
            // Retained continuity already owns a live expectation; replay would inflate evidence and shift its horizon.
            // Rearm only missing or expired rows still pending in the canonical inbox.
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

    /// Ingest notable resolutions directly into substrate, never back through the somatic bus, to prevent a body feedback loop.
    func drainFeltResolutionsIntoSubstrate(mindEpoch: UInt64? = nil) async {
        for felt in await organismKernel.drainResolutionFelt() {
            let isRelief = felt.kind == .relief
            var metadata: [String: JSONValue] = [
                "feltValence": .double(isRelief
                    ? min(0.6, 0.2 + 0.5 * felt.magnitude)
                    : -min(0.6, 0.2 + 0.6 * felt.magnitude)),
                "feltArousal": .double(isRelief ? 0.15 : 0.45),
                "resolutionKind": .string(felt.kind.rawValue),
            ]
            if let scope = felt.semanticScope {
                metadata[OrganismSemanticExpectation.mintMetadataKey] = .object([
                    OrganismSemanticExpectation.sessionField: .string(scope.sessionID),
                    OrganismSemanticExpectation.turnField: .string(scope.turnID),
                ])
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
            if await substrate.ingestResident(feltEvent, expectedEpoch: mindEpoch).accepted {
                scheduleDirtyMicrocycle(
                    reason: "felt_resolution:\(felt.kind.rawValue)"
                )
            }
        }
    }

    /// Dormant bodies owe no effect; awake bodies acknowledge only durable identity claims so retries cannot sleep twice.
    public func completeDreamSignal(id: UUID, occurredAt: Date, metadata: [String: JSONValue], epoch: UInt64, parent: Turn) async throws -> Bool {
        await bootstrap()
        guard !isFlushedForTermination else {
            throw PersistenceCoreError.ioFailure("dream completion awaits the running mind")
        }
        if let bootstrapFailure { throw PersistenceCoreError.ioFailure(bootstrapFailure) }
        guard await substrate.forgettingEpochs().mind == epoch else { throw CognitiveWriteDiscarded() }
        // Dream completion is independent of optional body effects; the journal checkpoint witnesses no-effect settlement.
        if !(await organismKernel.snapshot().enabled) {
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
            // Once admitted, Stop cannot abandon the body mutation's save.
            let saved = await settle { [self] in
                await self.settleDreamSignal(signal, mindEpoch: epoch, parent: parent)
            }
            try saved.get()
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
            return .failure(.ioFailure("Dream completion field repair remains owed: " + DreamPart.redact(error.localizedDescription)))
        }
        await drainFeltResolutionsIntoSubstrate(mindEpoch: mindEpoch)
        bodyReadOrder.write { cachedBodyRead = nil }
        guard await organismKernel.hasCompletedDream(signal.id),
              await persistOrganismContinuity(reason: "dream:\(signal.id.uuidString)") else {
            return .failure(.ioFailure("dream completion remains owed; body did not persist it"))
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
            try await organismKernel.ingest(signal, movesFeelings: CognitiveSomaticSignals.movesFeelings(kind))
            await drainFeltResolutionsIntoSubstrate()
            bodyReadOrder.write { cachedBodyRead = nil }
            if persistSynchronously {
                await persistOrganismContinuity(reason: "somatic:\(kind.rawValue)")
            } else {
                scheduleOrganismContinuityPersistence(reason: "somatic:\(kind.rawValue)")
            }
            if !isAdmissionClosed { await rescheduleResidualRepairDeadline() }
            publishRuntimeChange(reason: "somatic:\(kind.rawValue)")
        } catch {
            nativeLog("[organism] %@ field repair failed: %@", kind.rawValue, DreamPart.redact(error.localizedDescription))
        }
        // Replay follows canonical dream/REM writes and rereads their durable owners; the signal carries no payload.
        // One daily integrity pass covers out-of-process writes and crash-window event loss.
        if !isAdmissionClosed, kind == .dreamCompleted || kind == .remIntegrated {
            let reason = "replay_event:\(kind.rawValue)"
            // Replay owns flight and terminal accounting; journal acknowledgement prevents duplicate dream reflection.
            _ = await runEventDrivenReplay(reason: reason, material: reflectionMaterial)
        }
    }

    public func setOrganismKernelEnabled(_ enabled: Bool) async {
        await bootstrap()
        preferenceDefaults.set(enabled, forKey: Self.organismKernelEnabledKey)
        await refreshConfiguration()
        if enabled {
            // Enabling effects cannot reload continuity over the body restored during opening.
            await refreshOrganismBodySchema(reason: "enabled")
            await persistOrganismContinuity(reason: "enabled")
        }
        await rescheduleResidualRepairDeadline()
        publishRuntimeChange(reason: "configuration:organism")
    }

    public func setOrganismDebugBodyOverride(
        scenario rawScenario: String,
        ttlSeconds: TimeInterval = 120
    ) async throws -> OrganismSnapshot {
        let normalized = rawScenario.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let scenario = OrganismDebugBodyScenario(rawValue: normalized) else {
            throw OrganismDebugBodyOverrideError.unknownScenario(rawScenario)
        }
        let ttl = min(600, max(5, ttlSeconds))
        organismDebugBodyOverride = OrganismDebugBodyOverride(
            scenario: scenario,
            expiresAt: Date().addingTimeInterval(ttl)
        )
        await refreshOrganismBodySchema(reason: "debug override")
        let snapshot = await organismKernel.snapshot()
        publishRuntimeChange(reason: "organism:debug_override")
        return snapshot
    }

    public func clearOrganismDebugBodyOverride() async -> OrganismSnapshot {
        organismDebugBodyOverride = nil
        let phoneDelivery = await organismKernel.latestPrediction(ofKind: .phoneDelivery)
        var liveRead = await Self.makeOrganismBodyRead(
            dataRoot: dataRoot,
            mobileConfigured: await checkedPhoneNotificationConfiguration(),
            phoneDeliveryPrediction: phoneDelivery
        )
        liveRead.resourcePressureReading = (await resourcePressureSample()).reading
        await organismKernel.refreshBodySchema(liveRead)
        let snapshot = await organismKernel.snapshot()
        publishRuntimeChange(reason: "organism:debug_override_cleared")
        return snapshot
    }

    public func organismDebugBodyOverrideStatus() async -> OrganismDebugBodyOverrideStatus? {
        guard let override = activeOrganismDebugBodyOverride(now: Date()) else { return nil }
        return OrganismDebugBodyOverrideStatus(
            scenario: override.scenario,
            expiresAt: override.expiresAt
        )
    }

    public func organismSnapshot() async -> OrganismSnapshot {
        await refreshOrganismBodySchema(reason: "snapshot")
        return await organismKernel.snapshot()
    }

    /// Keep substrate and body epochs aligned on every exit so later caring, reaction and correction effects remain admissible.
    func syncBodyEpoch() async {
        let read = await organismKernel.epochAtRevision()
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
        // Reset's new epoch excludes old body effects, never mind effects; failed saves restore damaged-continuity protection.
        let wasRestoreFrozen = organismRestoreFailedHard
        if reset {
            persistedOrganismFile = nil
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

    /// Push quiet-hours invalidation into the body clock; unavailable preferences supply no diurnal input.
    private func refreshOrganismDiurnalClockIfInvalidated() async {
        guard !isFlushedForTermination, sourceWakes.clockDirty else { return }
        sourceWakes.clockDirty = false
        let window: TurnQuietHoursWindow?
        do { window = try TurnQuietHoursWindow.checkedRead(dataRoot: dataRoot) }
        catch {
            await organismKernel.configureDiurnalClock(nil)
            return
        }
        await organismKernel.configureDiurnalClock(
            window.flatMap { OrganismDiurnalClock(quietStartHour: $0.startHour, quietEndHour: $0.endHour) }
        )
    }

    func refreshOrganismBodySchema(reason _: String) async {
        let (sample, fixedAt) = await organismBodySample()
        let canonicalAffect = await substrate.canonicalAffectProjection(at: fixedAt)
        await organismKernel.refreshBodySchema(
            sample,
            canonicalAffect: canonicalAffect
        )
    }

    func organismBodySample() async -> (read: OrganismBodyRead, fixedAt: Date) {
        let (resourcePressure, fixedAt) = await resourcePressureSample()
        await refreshOrganismDiurnalClockIfInvalidated()
        var liveRead: OrganismBodyRead
        if let cached = cachedBodyRead, fixedAt.timeIntervalSince(cached.at) < 2.0 {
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
        if let override = organismDebugBodyOverride, override.expiresAt > fixedAt {
            return (Self.simulatedOrganismBodyRead(
                base: liveRead,
                scenario: override.scenario,
                now: fixedAt
            ), fixedAt)
        } else {
            organismDebugBodyOverride = nil
            return (liveRead, fixedAt)
        }
    }

    private func activeOrganismDebugBodyOverride(now: Date) -> OrganismDebugBodyOverride? {
        guard let override = organismDebugBodyOverride else { return nil }
        guard override.expiresAt > now else {
            organismDebugBodyOverride = nil
            return nil
        }
        return override
    }
}
