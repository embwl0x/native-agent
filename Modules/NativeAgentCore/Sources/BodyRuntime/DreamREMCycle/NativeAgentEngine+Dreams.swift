import Foundation
import MindCore
import SenseCore
import NativeAgentCore
import NativeAgentShared
import ProviderRouting
import PersistenceCore
// Blueprint: | `NativeAgentEngine+Dreams.swift` | Manual and scheduled dreams share one matter and delivery receipt; previews commit nothing |

extension NativeAgentEngine {
    public static func previewDream(dataRoot root: URL) async throws -> MindClockResult {
        let fields: [String: JSONValue] = ["preview": .bool(true), "effects": .string("none"), "execution": .string("preview")]
        guard root.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else {
            return NativeCognitionRuntime.recordClockRun("dream", .init("preview_refused",
                "Live dream providers are unavailable for an alternate data root; preview did not open it.", fields: fields))
        }
        try ProviderStreamGuardConfig.fromEnvironment().validate()
        let cognition = try requiredMind(for: root)
        let result: MindClockResult
        if let why = await cognition.mindPreviewRefusal() {
            result = .init("unavailable", why, fields: fields)
        } else {
            let impl = try await dreamCycle(dataRoot: root, preview: true)
            let report = try await impl.previewDream()
            var fields = fields
            fields["sessionsProcessed"] = .int(Int64(report.sessionsProcessed))
            fields["owedMomentsNotDrained"] = .bool(true)
            if report.disabled {
                result = .init("held", DreamREMGatePolicy.dreamDisabledDetail, fields: fields)
            } else if !report.errors.isEmpty {
                result = .init("unavailable", report.errors.joined(separator: "; "), fields: fields)
            } else if let generated = report.preview {
                fields["dream"] = generated
                if let night = report.careNight {
                    switch await cognition.substrate.previewCaresNight(night) {
                    case .unavailable(let why):
                        fields["careJudgments"] = .object(["outcome": .string("unavailable"), "why": .string(why)])
                        return NativeCognitionRuntime.recordClockRun("dream", .init("unavailable", why, fields: fields))
                    case .evaluated(let evaluation):
                        fields["careJudgments"] = .object([
                            "outcome": .string("evaluated_on_copy"), "answers": .array(evaluation.answers),
                            "stances": .array(evaluation.stances), "merges": .array(evaluation.merges),
                            "mergesMalformed": .int(Int64(evaluation.mergesMalformed)), "wouldMerge": .int(Int64(evaluation.wouldMerge)),
                            "wouldChangeStances": .int(Int64(evaluation.wouldChangeStances)), "wouldSettle": .int(Int64(evaluation.wouldSettle)),
                            "wouldLetGo": .int(Int64(evaluation.wouldLetGo)),
                        ])
                    }
                } else {
                    return NativeCognitionRuntime.recordClockRun("dream", .init("unavailable",
                        "The dream generated, but its care material was unavailable; no care verdict is available.", fields: fields))
                }
                result = .init("would_dream", """
                    Generated and decoded the real dream. Care answers, stance changes and merges were evaluated on a copy of current cares. Nothing was \
                    applied or recorded as learning; provider usage was spent.
                    """, fields: fields)
            } else {
                result = .init("held", report.skipReason ?? "No dream was generated; no verdict is available.", fields: fields)
            }
        }
        return NativeCognitionRuntime.recordClockRun("dream", result)
    }

    private static func dreamCycle(
        dataRoot root: URL, preview: Bool = false, evidence: SurpriseReading.Capture? = nil
    ) async throws -> DreamREMCycle {
        let cognition = try requiredMind(for: root)
        return try await DreamREMCycle(
            dataRoot: root,
            gate: CognitionViewFacade(dataRoot: root).dreamGate(),
            dreamMemoryDeltaProvider: DreamBackgroundWork.makeDreamMemoryDeltaProvider(dataRoot: root),
            dreamSurpriseProvider: DreamBackgroundWork.makeDreamSurpriseProvider(
                dataRoot: root, cognitionRuntime: cognition, capture: evidence
            ),
            dreamFeltSummaryProvider: DreamBackgroundWork.makeDreamFeltSummaryProvider(cognitionRuntime: cognition),
            dreamCareNightProvider: DreamBackgroundWork.makeDreamCareNightProvider(cognitionRuntime: cognition),
            dreamReceiptSink: preview ? nil : DreamBackgroundWork.makeDreamReceiptSink(cognitionRuntime: cognition),
            dreamMoodSink: preview ? nil : DreamBackgroundWork.makeDreamMoodSink(cognitionRuntime: cognition),
            mindEpoch: { await cognition.substrateForIntegration().forgettingEpochs().mind },
            lifecycleObserver: preview ? nil : cognition
        )
    }

    public static let remStagingCatchUpLimit = DreamBackgroundWork.remStagingCatchUpLimit

    @discardableResult
    public static func stagePendingREMProposalsAtLaunch(
        dataRoot: URL = PersistenceCore.defaultDataRoot(),
        limit: Int = remStagingCatchUpLimit,
        stager: REMApprovalStager? = nil
    ) async -> Int {
        await DreamBackgroundWork.stagePendingREMProposalsAtLaunch(
            dataRoot: dataRoot, limit: limit, stager: stager
        )
    }

}

extension NativeAgentEngine {
    public static func runDream(
        dataRoot root: URL,
        trigger: DreamTrigger = .schedule,
        parent: Turn? = nil,
        beganAt: Date = Date(),
        surface: Bool = true
    ) async throws -> [String: Any] {
        try await runDream(dataRoot: root, trigger: trigger, parent: parent, beganAt: beganAt, surface: surface, evidence: nil)
    }

    static func runDream(
        dataRoot root: URL,
        trigger: DreamTrigger = .schedule,
        parent: Turn? = nil,
        beganAt: Date = Date(),
        surface: Bool = true,
        evidence: SurpriseReading.Capture?,
        night: DreamNightShare? = nil
    ) async throws -> [String: Any] {
        let cause: Turn
        if let parent { cause = parent } else { cause = Turn(dataRoot: root, session: "dream") }
        let cognition = try requiredMind(for: root)
        let impl = try await dreamCycle(dataRoot: root, evidence: evidence)
        let report = try await DreamBackgroundWork.runDream(
            dataRoot: root, cycle: impl, cognitionRuntime: cognition,
            trigger: trigger, parent: cause, beganAt: beganAt, night: night
        )
        var response: [String: Any] = [
            "ok": report.errors.isEmpty || report.stopped, "backend": "swift", "force": false,
            "trigger": report.trigger.rawValue, "sessionsProcessed": report.sessionsProcessed,
            "entriesWritten": report.entriesWritten, "disabled": report.disabled, "errors": report.errors,
            "moreMessagesRemain": report.moreMessagesRemain,
            "dreamt": report.dreamt.map { ["title": $0.title, "summary": $0.summary, "mood": $0.mood] },
        ]
        response["entryDate"] = DreamREMSchedule.todayKey(now: beganAt)
        if let skipReason = report.skipReason { response["skipReason"] = skipReason }
        if let nightTotal = report.nightTotal { response["nightTotal"] = nightTotal }
        if let nightCovered = report.nightCovered { response["nightCovered"] = nightCovered }
        if !report.busy.isEmpty { response["busy"] = report.busy }
        if report.stopped {
            response["status"] = "stopped"
        } else if !report.errors.isEmpty {
            response["remedy"] = (report.repair ?? Repair.remedy(owner: "dream cycle",
                nextCall: .object(["tool": .string("app"), "input": .object(["action": .string("mind.dream")])]), tap: nil)).foundationObject
        }
        guard surface else { return response }
        return try await surfaceDream(response, dataRoot: root)
    }

    static func surfaceDream(_ response: [String: Any], dataRoot root: URL) async throws -> [String: Any] {
        var response = response
        let output = JSONValue.object(try NativeActionWire.jsonValueBody(response))
        let saved = try await settle { try await clockWork(dataRoot: root).surfaceDreamResult(output) }
        if case .object(let receipt) = saved {
            for (key, value) in receipt { response[key] = value.foundationObject }
        }
        return response
    }

    public static func runRem(dataRoot root: URL, force: Bool = true, repair: Bool = false) async throws -> [String: Any] {
        try await runRemWithEvidence(dataRoot: root, force: force, repair: repair).response
    }

    static func runRemWithEvidence(dataRoot root: URL, force: Bool, repair: Bool = false) async throws
        -> (response: [String: Any], completionEvidence: Experience.Ref?) {
        let cognition = try requiredMind(for: root)
        let impl = try DreamREMCycle(
            dataRoot: root,
            gate: try await CognitionViewFacade(dataRoot: root).dreamGateChecked(),
            mindEpoch: { await cognition.substrateForIntegration().forgettingEpochs().mind },
            remStageApproval: DreamBackgroundWork.makeREMProposalStager(dataRoot: root),
            lifecycleObserver: cognition
        )
        if repair {
            let archived = try await impl.repairREM()
            return (["ok": true, "archivedEntries": archived, "proposalsGenerated": 0, "repaired": true], nil)
        }
        let report = try await DreamBackgroundWork.runREM(
            dataRoot: root, cycle: impl, cognitionRuntime: cognition, force: force
        )
        var response: [String: Any] = [
            "ok": true, "backend": "swift", "force": force,
            "proposalsGenerated": report.proposalsGenerated, "evidenceDatesMin": report.evidenceDatesMin,
            "outcome": report.outcome.rawValue,
            "tombstoneSkips": report.tombstoneSkips, "growthMDEvicted": report.growthMDEvicted,
            "archivedEntries": report.archivedEntries,
        ]
        if let skipReason = report.skipReason { response["skipReason"] = skipReason }
        return (response, report.completionEvidence)
    }
}
