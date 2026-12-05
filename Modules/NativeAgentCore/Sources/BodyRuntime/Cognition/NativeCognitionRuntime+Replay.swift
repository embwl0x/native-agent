import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `NativeCognitionRuntime+Replay.swift` | Integrate retained replay evidence into cognition |

extension NativeCognitionRuntime {
    func handleEventDrivenReplayOutcome(
        _ outcome: LoopTickOutcome,
        reason: String
    ) async {
        switch outcome {
        case .completed:
            break
        case .skipped(let detail, _) where detail == "no new replay evidence":
            break
        case .skipped(let detail, _), .failed(error: let detail):
            await substrate.recordReceipt(
                kind: "replay.reconciliation_pending",
                payload: .object([
                    "reason": .string(reason),
                    "outcome": .string(String(detail.prefix(300))),
                    "waitingOn": .string("a committed dream/REM source change or an explicit replay request"),
                ])
            )
        }
    }

    func retainReflectionMaterial(_ material: ReplayReflectionMaterial, replacingConflicts: Bool) {
        if let held = replayReflectionMaterial {
            guard material.epoch >= held.epoch else { return }
            if material.epoch == held.epoch {
                replayReflectionMaterial = (held.epoch, held.causes.merging(material.causes) { old, new in replacingConflicts ? new : old })
                return
            }
        }
        replayReflectionMaterial = material
    }

    func runEventDrivenReplay(
        reason: String,
        material: ReplayReflectionMaterial? = nil
    ) async -> LoopTickOutcome {
        if let material { retainReflectionMaterial(material, replacingConflicts: true) }
        if eventReplayTask != nil { eventReplayAgain = true }
        if eventReplayTask == nil {
            guard !isAdmissionClosed else { return .skipped(reason: "runtime stopping") }
            eventReplayTask = Task {
                var result: LoopTickOutcome
                repeat {
                    self.eventReplayAgain = false
                    result = await self.runReplay(reason: reason, requiringFreshInput: true)
                    if !self.eventReplayAgain {
                        await self.handleEventDrivenReplayOutcome(result, reason: reason)
                    }
                    await self.reportLoopOutcome(loopId: "cognition_replay", outcome: result)
                    let complete: Bool = switch result {
                    case .completed: true
                    case .skipped(let detail, _): detail == "no new replay evidence"
                    case .failed: false
                    }
                    // Integrate any commit arriving after captured inputs before reflecting its material.
                    if complete && !self.eventReplayAgain, let material = self.replayReflectionMaterial {
                        self.replayReflectionMaterial = nil
                        await self.scheduleEventDrivenReflection(reason: "reflection_" + reason, material: material)
                    }
                } while self.eventReplayAgain && !self.isAdmissionClosed
                self.eventReplayTask = nil
                return result
            }
        }
        guard let flight = eventReplayTask else { return .failed(error: "replay flight not retained") }
        return await flight.value
    }

    @discardableResult
    public func runReplay(reason: String, requiringFreshInput: Bool = false) async -> LoopTickOutcome {
        await bootstrap()
        if let bootstrapFailure { return .failed(error: bootstrapFailure) }
        if let replayTask {
            let result = await replayTask.value
            guard requiringFreshInput else { return result }
            // Start a fresh pass after the prior flight clears so inputs include this event's later commit.
            return await runReplay(reason: reason)
        }
        guard !isAdmissionClosed else { return .skipped(reason: "runtime stopping") }
        let flight = Task {
            let result = await self.performReplay(reason: reason)
            self.replayTask = nil
            Self.beatReplay(result)
            return result
        }
        replayTask = flight
        return await flight.value
    }

    /// One beat per replay pass, whichever path started it; a caller that joins the flight shares its beat. Finding no new evidence is a pass that
    /// found nothing.
    private static func beatReplay(_ result: LoopTickOutcome) {
        if case .skipped(let reason, _) = result, reason == "no new replay evidence" {
            OrganJudge.beat("cognition_replay", .nothing, note: reason, cadence: substrateClockCadence)
        } else {
            OrganJudge.beat("cognition_replay", tick: result, cadence: substrateClockCadence)
        }
    }

    private func performReplay(reason: String) async -> LoopTickOutcome {
        let configuration = await substrate.configurationSnapshot()
        guard configuration.enabled else {
            return .skipped(reason: LoopTickOutcome.offPrefix + "cognitive replay disabled")
        }
        do {
            let persistenceEnabled = configuration.persistenceEnabled
            let epoch = await substrate.forgettingEpochs().mind
            let input = await makeReplayIntegrationInput(reason: reason)
            let result = try await substrate.integrateReplayChecked(input, epoch: epoch)
            if !result.episodeIds.isEmpty || !result.schemaProposalIds.isEmpty || !result.timelineEventIds.isEmpty {
                scheduleDirtyMicrocycle(reason: "replay_integration")
                publishRuntimeChange(reason: "replay:committed")
            }
            guard input.unavailableEvidence.isEmpty else {
                return .failed(error: "replay input incomplete; independently committed artifacts kept: " + input.unavailableEvidence.joined(separator: "; "))
            }
            guard !result.episodeIds.isEmpty || !result.schemaProposalIds.isEmpty || !result.timelineEventIds.isEmpty else {
                return .skipped(reason: "no new replay evidence")
            }
            publishRuntimeChange(reason: "replay:completed")
            return .completed(result: persistenceEnabled
                ? "replay artifacts and lineage committed atomically"
                : "replay evidence integrated in memory-only mode")
        } catch is CognitiveWriteDiscarded {
            return .skipped(reason: "mind cleared during replay")
        } catch {
            publishRuntimeChange(reason: "replay:failed")
            return .failed(error: "cognitive replay failed: \(error.localizedDescription)")
        }
    }

    func makeReplayIntegrationInput(reason: String) async -> CognitiveReplayIntegrationInput {
        let root = dataRoot
        var unavailable: [String] = []
        let diary = FileBackedDreamDiary(dataRoot: root).listEntriesChecked(limit: 8)
        if diary.storageUnreadable { unavailable.append("dream_diary: the diary could not be listed") }
        unavailable += diary.failures.sorted { $0.key < $1.key }.map { "dream_diary/\($0.key): \($0.value)" }
        let dreamEntries = diary.entries
            .compactMap { entry -> CognitiveDreamReplayReference? in
                guard let content = entry.content?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !content.isEmpty else { return nil }
                return CognitiveDreamReplayReference(
                    id: entry.filename ?? entry.date,
                    date: entry.date,
                    filename: entry.filename,
                    content: content
                )
            }

        let rem = REMProposalStore(dataRoot: root).loadAllChecked()
        unavailable += rem.unreadable.map { "rem_proposals/\($0)" }
        let remProposals = rem.rows
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id < rhs.id
            }
            .prefix(8)
            .map { row in
                CognitiveREMProposalReference(
                    id: row.id,
                    target: row.targetDoc,
                    text: row.proposalText,
                    evidenceDates: row.evidenceDates,
                    confidence: row.confidence,
                    createdAt: row.createdAt
                )
            }

        return CognitiveReplayIntegrationInput(
            reason: reason,
            dreamEntries: dreamEntries,
            remProposals: Array(remProposals),
            unavailableEvidence: unavailable
        )
    }
}
