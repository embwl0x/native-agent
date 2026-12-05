import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `NativeCognitionRuntime+Lifecycle.swift` | Bootstrap the mind, close admission and settle final saves |

extension NativeCognitionRuntime {
    var mindStarted: Bool { bootstrapTask != nil }

    public func bootstrap() async {
        if bootstrapTask == nil {
            guard !isFlushedForTermination else { return }
            bootstrapTask = Task { await self.bootstrapBody() }
        }
        await bootstrapTask?.value
    }

    private func bootstrapBody() async {
        await studioJournalBus.install { [weak self, substrate] entry in
            await self?.bootstrap()
            await substrate.ingestStudioJournalEntry(entry)
        }
        await startPursuitObservationIfNeeded()
        await refreshConfiguration()
        // Restore and interrupted-fold recovery exclude folds, Clear and Reset until opening completes.
        await enterDoor()
        do {
            if let cognitiveStoreOpeningFailure {
                throw PersistenceCoreError.ioFailure(cognitiveStoreOpeningFailure)
            }
            try await substrate.restorePersistentState()
        } catch {
            bootstrapFailure = "cognitive restore failed: \(error.localizedDescription)"
            await substrate.recordReceipt(
                kind: "lifecycle.restore_failed",
                payload: .object(["error": .string(String(describing: error))])
            )
        }
        await restoreOrganismContinuityIfAvailable()
        await syncBodyEpoch()
        await substrate.adoptRecentDoses(await organismKernel.recentDoses())
        await refoldCutMoments()
        await admitOwedMomentsAgain()
        leaveDoor()
        guard !isFlushedForTermination else { return }
        await restoreProviderVitalsSnapshot()
        await startApprovalLifecycleObservationIfNeeded()
        let wakeAt = now()
        let wakeStamp = String(format: "%.0f", wakeAt.timeIntervalSince1970.rounded(.towardZero) + 0)
        let wakeEvent = CognitiveEvent(
            id: "app-wake:\(wakeStamp)",
            kind: .appWake,
            subject: CognitiveSubjectReference(type: "app", id: "NativeAgent", label: "NativeAgent"),
            sourceClass: .observed,
            occurredAt: wakeAt,
            summary: "NativeAgent app launched or resumed",
            importance: 0.35
        )
        await substrate.observe(wakeEvent)
        await somaticSignalBus.observe(wakeEvent)
        scheduleDirtyMicrocycle(reason: "app_wake_reconciliation")
        // Readers join restored bootstrap state; independent launch chores must not block turns.
        guard !isAdmissionClosed else { return }
        bootstrapChoresTask = Task { await self.bootstrapChores() }
    }

    private func bootstrapChores() async {
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        await settleReadRepairsAlreadyPaid()
        await reconcilePendingApprovalExpectationsAtBootstrap()
        await restoreProviderLifecycleEvidence()
        await finishOwedCarriedSettlements()
        await startPursuitRefresh()
        await refreshOrganismBodySchema(reason: "bootstrap")
        await persistOrganismContinuity(reason: "bootstrap")
        await rescheduleResidualRepairDeadline()
        await rescheduleCognitionMaintenanceDeadline()
        publishRuntimeChange(reason: "bootstrap")
        guard !isAdmissionClosed, !Task.isCancelled else { return }
        await liveOwedMomentsAtWake()
    }

    /// All sleep callers join one settlement through settle so cancellation cannot abandon it; the result records what landed.
    public func sleep() async -> NativeCognitionSleepOutcome {
        if let sleepTask { return await sleepTask.value }
        isFlushedForTermination = true
        admissionClosed = true
        let task = Task<NativeCognitionSleepOutcome, Never> { [self] in
            await settle { await self.sleepSettlement() }
        }
        sleepTask = task
        return await task.value
    }

    public func beginClosingAdmission() {
        admissionClosed = true
        attention.weighing?.cancel()
    }

    public func closeAdmission() async {
        admissionClosed = true
        attention.weighing?.cancel()
        if let admissionCloseTask {
            await admissionCloseTask.value
            return
        }
        let task = Task<Void, Never> { [self] in
            await settle { await self.closeAdmissionSettlement() }
        }
        admissionCloseTask = task
        await task.value
    }

    private func closeAdmissionSettlement() async {
        admissionClosed = true
        attention.weighing?.cancel()
        await bootstrapTask?.value
        sourceWakes.cancelObservations()
        let producers = [rhythm.observation, rhythm.refresh, bootstrapChoresTask,
            reflectionEventTask, studioCanonTask, horizonRefreshTask,
            pursuitRefreshTask, carriedSayTask, pursuitObservationTask, carriedExperienceObservationTask, turnIdleObservationTask,
            sourceWakes.canonObservation, sourceWakes.horizonObservation,
            sourceWakes.peopleObservation, sourceWakes.clockObservation, sourceWakes.careObservation]
        for producer in producers { producer?.cancel() }
        for producer in producers { await producer?.value }
        await eventReplayTask?.value
        await replayTask?.value
        settleRhythmForSleep()
        bootstrapChoresTask = nil
        studioCanonTask = nil
        horizonRefreshTask = nil
        pursuitRead.write { pursuitReadRevision = nil }
        pursuitRefreshQueued = false
        pursuitObservationTask = nil
        carriedExperienceObservationTask = nil
        turnIdleObservationTask = nil
        carriedSayTask = nil
        pursuitRefreshTask = nil
        await withdrawCognitionDeadlines()
        await microcycleTask?.value
        microcycleTask = nil
        reflectionEventTask = nil
        _ = await drainAttentionAdmission()
    }

    private func sleepSettlement() async -> NativeCognitionSleepOutcome {
        isFlushedForTermination = true
        await closeAdmission()
        approvalLifecycleObservationTask?.cancel()
        await approvalLifecycleObservationTask?.value
        approvalLifecycleObservationTask = nil
        var attentionSettled = false
        while true {
            attentionSettled = await drainAttentionAdmission()
            if attention.handoffs.isEmpty { break }
            await joinHandoffs()
        }
        let sleepAt = now()
        let sleepStamp = String(format: "%.0f", sleepAt.timeIntervalSince1970.rounded(.towardZero) + 0)
        let sleepEvent = CognitiveEvent(
            id: "app-sleep:\(sleepStamp)",
            kind: .appSleep,
            subject: CognitiveSubjectReference(type: "app", id: "NativeAgent", label: "NativeAgent"),
            sourceClass: .observed,
            occurredAt: sleepAt,
            summary: "NativeAgent app is terminating",
            importance: 0.35
        )
        guard bootstrapTask != nil else {
            return NativeCognitionSleepOutcome(substrate: "not opened: nothing of the agent's was written",
                                               body: "not opened: nothing of the agent's was written", unlivedMoments: nil)
        }
        // Record appSleep once after folds; failed restores stay write-blocked while independently restored parts still save.
        var substrateResult = "saved"
        if bootstrapFailure == nil {
            await substrate.observe(sleepEvent)
            do { _ = try await substrate.runMaintenanceChecked(reason: "app termination") } catch {
                substrateResult = "maintenance not saved: \(error)"
            }
            do { try await substrate.persistAffectAndNodes() } catch {
                substrateResult += "; checkpoint not saved: \(error)"
            }
            if !attentionSettled {
                let detail = "attention settlement incomplete: pending landing, claim, or drive return remains unsettled"
                substrateResult = substrateResult == "saved" ? detail : substrateResult + "; " + detail
            }
        } else {
            substrateResult = "not saved: the agent's substrate restore failed this session"
        }
        await somaticSignalBus.observe(sleepEvent)
        let bodySaved = await persistOrganismContinuity(reason: "app termination")
        // Snapshot provider vitals after lifecycle settlement so the final event cannot be omitted.
        await persistProviderVitalsSnapshot()
        let unlived = try? await cognitiveStore?.unlivedMomentCount()
        let outcome = NativeCognitionSleepOutcome(
            substrate: substrateResult,
            body: bodySaved ? "saved" : (organismRestoreFailedHard ? "not saved: frozen after a failed restore" : "not saved"),
            unlivedMoments: unlived)
        await substrate.recordReceipt(kind: "lifecycle.sleep", payload: .object([
            "substrate": .string(outcome.substrate), "body": .string(outcome.body),
            "unlivedMoments": unlived.map { .int(Int64($0)) } ?? .null,
        ]))
        return outcome
    }
}
