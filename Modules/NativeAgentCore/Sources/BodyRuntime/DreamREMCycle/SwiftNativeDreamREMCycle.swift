import NativeAgentShared
import ProviderRouting
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `SwiftNativeDreamREMCycle.swift` | Dispatch cycle work and retain dream and REM accounting |

public actor SwiftNativeDreamREMCycle {
    private let dataRoot: URL
    private let dreamRunner: DreamCycleRunner
    private let remConsolidator: REMConsolidator

    public init(
        dataRoot: URL,
        gate: DreamREMGatePolicy? = nil,
        dreamMemoryDeltaProvider: DreamMemoryDeltaProvider? = nil,
        dreamSurpriseProvider: DreamSurpriseProvider? = nil,
        dreamFeltSummaryProvider: DreamFeltSummaryProvider? = nil,
        dreamFeltOriginProvider: DreamFeltOriginProvider? = nil,
        dreamCareNightProvider: DreamCareNightProvider? = nil,
        dreamReceiptSink: DreamReceiptSink? = nil,
        dreamMoodSink: DreamDatedMoodSink? = nil,
        mindEpoch: @escaping @Sendable () async -> UInt64,
        remStageApproval: REMApprovalStager? = nil,
        lifecycleObserver: (any LLMCallLifecycleObserving)? = nil
    ) throws {
        self.dataRoot = dataRoot
        let effectiveGate = try gate ?? DreamREMGatePolicy(policy: SwiftNativeTrustCenter(dataRoot: dataRoot).loadSavedPolicyChecked())
        let llm = makeResidentProviderLLMClient(
            dataRoot: dataRoot, lifecycleObserver: lifecycleObserver)
        let personaRoot = PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot)
        self.dreamRunner = DreamCycleRunner(
            dataRoot: dataRoot,
            personaRoot: personaRoot,
            llm: llm,
            memoryDeltaProvider: dreamMemoryDeltaProvider ?? { _ in [] },
            surpriseProvider: dreamSurpriseProvider ?? { _, _ in "" },
            feltSummaryProvider: dreamFeltSummaryProvider ?? { nil },
            feltOriginProvider: dreamFeltOriginProvider ?? { [] },
            careNightProvider: dreamCareNightProvider ?? { throw PersistenceCoreError.ioFailure("care night evidence provider is unavailable") },
            receiptSink: dreamReceiptSink ?? { _, _ in throw PersistenceCoreError.ioFailure("dream receipt delivery is unavailable") },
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
        // Preview may assemble, generate and decode only; it cannot mutate lifecycle, journal, memory, mood or care state.
        return try await dreamRunner.runNightlyDreamCycle(trigger: .manual, preview: true)
    }

    public func runDream(trigger: DreamTrigger, delivery: DreamEffectSink? = nil,
                         parent: Turn? = nil, beganAt: Date = Date()) async throws -> DreamReport {
        try requireLiveProviders()
        let report: DreamReport
        do {
            report = try await dreamRunner.runNightlyDreamCycle(trigger: trigger, delivery: delivery, parent: parent, beganAt: beganAt)
        } catch let stopped as CancellationError {
            throw stopped
        } catch {
            await RepairOwed.owe(dataRoot, id: "dream-repair:" + UUID().uuidString, kind: .run,
                operation: "dream", owner: "dream cycle", words: error.localizedDescription,
                nextCall: ToolFailureError.call("app", ["action": .string("mind.dream")])).value
            throw error
        }
        if report.disabled {
            throw DreamREMCycleError.cycleDisabled(
                error: "dream_cycle_disabled",
                detail: DreamREMGatePolicy.dreamDisabledDetail
            )
        }
        // A stopped dream reports its stop among its errors; a stop is not owed.
        if report.stopped {
            if report.entriesWritten == 0, report.effectsSettled == 0, report.lessonsSaved == 0 { throw CancellationError() }
            return report
        }
        if !report.errors.isEmpty {
            let fields: [String: JSONValue] = if case .object(let fields)? = report.repair { fields } else { [:] }
            let owner: String = if case .string(let owner)? = fields["owner"] { owner } else { "dream cycle" }
            let tap: String? = if case .string(let tap)? = fields["tap"] { tap } else { nil }
            await RepairOwed.owe(dataRoot, id: "dream-repair:" + UUID().uuidString, kind: .run,
                operation: "dream", owner: owner, words: report.errors.joined(separator: "\n"),
                nextCall: tap == nil ? ToolFailureError.call("app", ["action": .string("mind.dream")]) : nil,
                tap: tap).value
        } else if report.entriesWritten > 0 || report.effectsSettled > 0 {
            await RepairOwed.settle(dataRoot, operation: "dream",
                evidence: .init(source: "dream_diary", id: NativeTimestampFormat.fractionalZulu(Date()))).value
        }
        return report
    }

    public func repairREM() async throws -> Int {
        try await remConsolidator.repairPendingWork()
    }

    public func runREM(force: Bool) async throws -> REMReport {
        try requireLiveProviders()
        // Force bypasses weekly freshness rather than policy admission.
        return try await remConsolidator.runWeeklyREM(force: force)
    }

    private func requireLiveProviders() throws {
        guard dataRoot.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            throw DreamREMCycleError.underlying("background providers are unavailable for an alternate data root")
        }
    }

}
