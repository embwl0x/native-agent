import Foundation
import SenseCore
import MindCore
import NativeAgentCore
import DeskCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `NativeCognitionRuntime+Deadlines.swift` | Register and fire coalesced cognition deadlines |


struct CoalescingDeadline {
    let id = UUID().uuidString
    private(set) var generation: UInt64 = 0
    var scheduledAt: Date?
    var armed: Bool { scheduledAt != nil }

    @discardableResult
    mutating func invalidate() -> UInt64 {
        generation &+= 1
        scheduledAt = nil
        return generation
    }

    mutating func consumeForFire() {
        scheduledAt = nil
    }
}

extension NativeCognitionRuntime {
    @discardableResult
    public func runMicrocycle(reason: String) async -> LoopTickOutcome {
        await bootstrap()
        if let bootstrapFailure {
            OrganJudge.beat("microcycle", .failed, note: bootstrapFailure)
            return .failed(error: bootstrapFailure)
        }
        do {
            let snapshot = try await substrate.runMicrocycleChecked(reason: reason)
            guard snapshot != nil else {
                let configuration = await substrate.configurationSnapshot()
                guard configuration.enabled && configuration.backgroundMicrocyclesEnabled else {
                    OrganJudge.beatOff("microcycle", because: "inner life or background thinking is off")
                    return .skipped(reason: "inner life or background thinking is off")
                }
                return .notNeeded("nothing new to settle since the last pass")
            }
            publishRuntimeChange(reason: "microcycle:completed")
            OrganJudge.beat("microcycle", .worked, note: "settled the cognitive field")
            return .completed(result: "cognitive field settled through checked persistence")
        } catch {
            publishRuntimeChange(reason: "microcycle:failed")
            OrganJudge.beat("microcycle", .failed, note: error.localizedDescription)
            return .failed(error: "cognitive microcycle failed: \(error.localizedDescription)")
        }
    }

    func scheduleDirtyMicrocycle(
        reason: String
    ) {
        guard !isAdmissionClosed, mindStarted else { return }
        microcycleTelemetry.scheduledSignalCount &+= 1
        if microcycleTask != nil {
            microcycleTelemetry.coalescedReplacementCount &+= 1
        }
        microcycleTelemetry.lastScheduledAt = now()
        microcycleTelemetry.lastReason = String(reason.prefix(160))
        microcycleDirty = true
        guard microcycleTask == nil else { return }
        microcycleTask = Task { [weak self] in
            await self?.drainMicrocycles()
        }
    }

    private func drainMicrocycles() async {
        while microcycleDirty, !isAdmissionClosed, !Task.isCancelled {
            microcycleDirty = false
            guard let reason = microcycleTelemetry.lastReason else {
                let failure = "The dirty microcycle has no source reason."
                OrganJudge.beat("microcycle", .failed, note: failure)
                break
            }
            await runScheduledMicrocycle(reason: reason)
        }
        microcycleTask = nil
    }

    private func runScheduledMicrocycle(reason: String) async {
        let startedAt = now()
        let monotonicStartedAt = monotonicNowNanoseconds()
        microcycleTelemetry.executedCount &+= 1
        microcycleTelemetry.lastStartedAt = startedAt
        let outcome = await runMicrocycle(reason: reason)
        switch outcome {
        case .completed:
            microcycleTelemetry.completedCount &+= 1
            microcycleTelemetry.lastOutcome = "completed"
        case .skipped:
            microcycleTelemetry.skippedCount &+= 1
            microcycleTelemetry.lastOutcome = "skipped"
        case .failed:
            microcycleTelemetry.failedCount &+= 1
            microcycleTelemetry.lastOutcome = "failed"
        }
        let finishedAt = now()
        let monotonicFinishedAt = monotonicNowNanoseconds()
        microcycleTelemetry.lastFinishedAt = finishedAt
        let elapsedNanoseconds = monotonicFinishedAt >= monotonicStartedAt
            ? monotonicFinishedAt - monotonicStartedAt
            : 0
        microcycleTelemetry.lastDurationMilliseconds = Int(min(
            elapsedNanoseconds / 1_000_000,
            UInt64(Int.max)
        ))
        await caresSourceChanged()
        await rescheduleCognitionMaintenanceDeadline()
        publishRuntimeChange(reason: "microcycle_settlement:finished")
        await rescheduleResidualRepairDeadline()
    }

    public func microcycleTelemetrySnapshot() -> CognitiveMicrocycleTelemetry {
        microcycleTelemetry
    }

    @discardableResult
    public func runMaintenance(reason: String, runNow: Bool = false) async -> LoopTickOutcome {
        let outcome = await performMaintenance(reason: reason, runNow: runNow)
        if !runNow {
            OrganJudge.beat(MindClockVerb.maintenance.organ, tick: outcome, cadence: Self.substrateClockCadence)
        }
        return outcome
    }

    private func performMaintenance(reason: String, runNow: Bool) async -> LoopTickOutcome {
        await bootstrap()
        if let bootstrapFailure { return .failed(error: bootstrapFailure) }
        do {
            let configuration = await substrate.configurationSnapshot()
            let persistenceEnabled = configuration.persistenceEnabled
            switch try await substrate.runMaintenanceChecked(reason: reason, satisfyWait: runNow) {
            case .ran: maintenanceFailure = nil
            case .disabled:
                return .off("cognition disabled")
            case .notDue:
                await rescheduleCognitionMaintenanceDeadline()
                return .notNeeded("cognitive maintenance not due yet")
            case .busy:
                return .busy("another maintenance pass or microcycle commit is in flight")
            }
            await rescheduleCognitionMaintenanceDeadline()
            publishRuntimeChange(reason: "maintenance:completed")
            return .completed(result: persistenceEnabled
                ? "cognitive maintenance checkpoint and receipt are durable"
                : "cognitive maintenance completed in memory-only mode")
        } catch {
            maintenanceFailure = error.localizedDescription
            let generation = cognitionDeadline.invalidate()
            publishRuntimeChange(reason: "maintenance:failed")
            await OneClock.at(dataRoot).release(held: maintenanceDeadlineID, order: generation)
            return .failed(error: "cognitive maintenance failed: \(error.localizedDescription)")
        }
    }

    private var residualDeadlineID: String { "cognition:residual:" + residualDeadline.id }
    private var maintenanceDeadlineID: String { "cognition:maintenance:" + cognitionDeadline.id }

    func withdrawCognitionDeadlines() async {
        let residualGeneration = residualDeadline.invalidate()
        let maintenanceGeneration = cognitionDeadline.invalidate()
        let clock = OneClock.at(dataRoot)
        await clock.release(held: residualDeadlineID, order: residualGeneration)
        await clock.release(held: maintenanceDeadlineID, order: maintenanceGeneration)
    }

    func rescheduleResidualRepairDeadline(afterUnappliedPass: Bool = false) async {
        guard !isAdmissionClosed, mindStarted else { return }
        let generation = residualDeadline.invalidate()
        let opportunity = await organismKernel.residualRepairOpportunity()
        guard generation == residualDeadline.generation else { return }
        considerStudioCanonTending()
        considerHorizonExpectations()
        considerRhythm()
        let repairWake = opportunity.nextWakeAt ?? (afterUnappliedPass && opportunity.ready ? nil : opportunity.nextRepairAt)
        guard let deadline = [repairWake, nextCognitiveSourceWake(at: now())]
            .compactMap({ $0 }).min(),
            deadline.timeIntervalSinceNow.isFinite else {
            await OneClock.at(dataRoot).release(held: residualDeadlineID, order: generation)
            return
        }
        await OneClock.at(dataRoot).hold(residualDeadlineID, until: deadline, order: generation) { [weak self] _, _ in
            await self?.runResidualRepairDeadline(generation: generation)
        }
    }

    private func runResidualRepairDeadline(generation: UInt64) async {
        guard generation == residualDeadline.generation else { return }
        let opportunity = await organismKernel.residualRepairOpportunity()
        guard generation == residualDeadline.generation else { return }
        guard opportunity.ready else {
            await rescheduleResidualRepairDeadline()
            return
        }
        var repaired = false
        do {
            let receipt = try await organismKernel.runResidualRepairIfDue {
                await self.residualDeadline.generation == generation
            }
            if let receipt {
                repaired = true
                await settle {
                    let saved = await self.persistOrganismContinuity(reason: "residual_pressure_repair")
                    await self.publishRuntimeChange(reason: "residual_repair:completed")
                    let result = saved ? MindClockResult("repaired", "repaired residual pressure and saved it")
                        : MindClockResult("failed", "repaired residual pressure in memory; continuity was not saved")
                    await self.beat(.residualRepair, result.recording(receipt))
                }
            } else if generation == residualDeadline.generation {
                beat(.residualRepair, .init("nothing", "no bounded field repair was applied"))
            }
        } catch {
            guard generation == residualDeadline.generation, !Task.isCancelled else { return }
            beat(.residualRepair, .init("failed", DreamPart.redact(error.localizedDescription)))
        }
        guard generation == residualDeadline.generation else { return }
        await rescheduleResidualRepairDeadline(afterUnappliedPass: !repaired)
    }

    public func repairDueResidualForDoctor() async -> Bool {
        await bootstrap()
        guard !isAdmissionClosed else { return false }
        guard await organismKernel.residualRepairOpportunity().ready else { return false }
        let before = await organismKernel.snapshot().dreamRepairSummary.receiptCount
        let generation = residualDeadline.invalidate()
        await OneClock.at(dataRoot).release(held: residualDeadlineID, order: generation)
        await runResidualRepairDeadline(generation: generation)
        let after = await organismKernel.snapshot().dreamRepairSummary.receiptCount
        let stillReady = await organismKernel.residualRepairOpportunity().ready
        return after > before && !stillReady
    }

    func rescheduleCognitionMaintenanceDeadline(
        force: Bool = false
    ) async {
        guard !isAdmissionClosed, mindStarted, maintenanceFailure == nil else { return }
        let currentGeneration = cognitionDeadline.generation
        let opportunity = await substrate.maintenanceOpportunity()
        guard !isAdmissionClosed, cognitionDeadline.generation == currentGeneration else { return }
        guard let deadline = opportunity.nextMaintenanceAt, deadline.timeIntervalSinceNow.isFinite else {
            let generation = cognitionDeadline.invalidate()
            await OneClock.at(dataRoot).release(held: maintenanceDeadlineID, order: generation)
            return
        }
        if !force,
           cognitionDeadline.scheduledAt == deadline,
           cognitionDeadline.armed {
            return
        }
        let generation = cognitionDeadline.invalidate()
        cognitionDeadline.scheduledAt = deadline
        await OneClock.at(dataRoot).hold(maintenanceDeadlineID, until: deadline, order: generation) { [weak self] _, _ in
            await self?.runCognitionMaintenanceDeadline(
                generation: generation,
                scheduledAt: deadline
            )
        }
    }

    private func runCognitionMaintenanceDeadline(
        generation: UInt64,
        scheduledAt: Date
    ) async {
        guard generation == cognitionDeadline.generation else { return }
        cognitionDeadline.consumeForFire()
        guard now() >= scheduledAt else {
            await rescheduleCognitionMaintenanceDeadline()
            return
        }
        let outcome = await runMaintenance(reason: "cognition_maintenance_deadline")
        await reportLoopOutcome(loopId: "cognition_maintenance", outcome: outcome)
    }

    func reportLoopOutcome(
        loopId: String,
        outcome: LoopTickOutcome
    ) async {
        let tick: LoopTickOutcome
        switch outcome {
        case .completed(let detail):
            tick = .completed(result: detail.map { String($0.prefix(200)) })
        case .skipped(let reason, let healthNeutral, let kind):
            tick = .skipped(reason: String(reason.prefix(180)), healthNeutral: healthNeutral, kind: kind)
        case .failed(let error):
            tick = .failed(error: String(error.prefix(180)))
        }
        await SenseCore.BackgroundLoopLifetimes.shared
            .recordOutOfBandOutcome(loopId: loopId, outcome: tick)
    }

    public func reanchorDeadlinesAfterWake() async {
        guard bootstrapTask != nil, !isAdmissionClosed else { return }
        sourceWakes.canonDirty = true
        sourceWakes.horizonDirty = true
        sourceWakes.clockDirty = true
        await rescheduleCognitionMaintenanceDeadline(force: true)
        await rescheduleResidualRepairDeadline()
    }
}
