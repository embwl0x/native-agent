import NativeAgentShared
import ProviderRouting
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `DreamREMCycle.swift` | Dispatch the dream and REM passes with their live providers |

public actor DreamREMCycle {
    private let dataRoot: URL
    private let dreamRunner: DreamCycleRunner
    private let remConsolidator: REMConsolidator

    public init(
        dataRoot: URL,
        gate: DreamREMGatePolicy? = nil,
        dreamMemoryDeltaProvider: DreamMemoryDeltaProvider? = nil,
        dreamSurpriseProvider: DreamSurpriseProvider? = nil,
        dreamFeltSummaryProvider: DreamFeltSummaryProvider? = nil,
        dreamCareNightProvider: DreamCareNightProvider? = nil,
        dreamReceiptSink: DreamReceiptSink? = nil,
        dreamMoodSink: DreamDatedMoodSink? = nil,
        mindEpoch: @escaping @Sendable () async -> UInt64,
        remStageApproval: REMApprovalStager? = nil,
        lifecycleObserver: (any LLMCallLifecycleObserving)? = nil
    ) throws {
        self.dataRoot = dataRoot
        let effectiveGate = try gate ?? DreamREMGatePolicy(policy: TrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked())
        let llm = makeResidentProviderLLMClient(
            dataRoot: dataRoot, lifecycleObserver: lifecycleObserver)
        let personaRoot = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        self.dreamRunner = DreamCycleRunner(
            dataRoot: dataRoot,
            personaRoot: personaRoot,
            llm: llm,
            memoryDeltaProvider: dreamMemoryDeltaProvider ?? { _ in .nothing },
            surpriseProvider: dreamSurpriseProvider ?? { _, _ in ("", "") },
            feltSummaryProvider: dreamFeltSummaryProvider ?? { nil },
            careNightProvider: dreamCareNightProvider ?? { _, _ in throw PersistenceCoreError.ioFailure("care night evidence provider is unavailable") },
            receiptSink: dreamReceiptSink ?? { _, _, _ in throw PersistenceCoreError.ioFailure("dream receipt delivery is unavailable") },
            datedMoodSink: dreamMoodSink,
            mindEpoch: mindEpoch,
            gate: effectiveGate
        )
        self.remConsolidator = REMConsolidator(
            dataRoot: dataRoot,
            personaRoot: personaRoot,
            llm: llm,
            gate: effectiveGate,
            stageApproval: remStageApproval
        )
    }

    public func previewDream() async throws -> DreamReport {
        try requireLiveProviders()
        return try await dreamRunner.runNightlyDreamCycle(trigger: .manual, preview: true)
    }

    public func runDream(trigger: DreamTrigger, delivery: DreamEffectSink? = nil,
                         parent: Turn? = nil, beganAt: Date = Date(), night: DreamNightShare? = nil) async throws -> DreamReport {
        try requireLiveProviders()
        let report = try await dreamRunner.runNightlyDreamCycle(trigger: trigger, delivery: delivery, parent: parent, beganAt: beganAt, night: night)
        if report.disabled {
            throw DreamREMCycleError.cycleDisabled(
                error: "dream_cycle_disabled",
                detail: DreamREMGatePolicy.dreamDisabledDetail
            )
        }
        if report.stopped, report.entriesWritten == 0, report.effectsSettled == 0, report.lessonsSaved == 0 { throw CancellationError() }
        return report
    }

    public func repairREM() async throws -> Int {
        try await remConsolidator.repairPendingWork()
    }

    public func runREM(force: Bool) async throws -> REMReport {
        try requireLiveProviders()
        return try await remConsolidator.runWeeklyREM(force: force)
    }

    private func requireLiveProviders() throws {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            throw DreamREMCycleError.underlying("background providers are unavailable for an alternate data root")
        }
    }

}
