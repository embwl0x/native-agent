import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AdaptiveMemoryPromoter+PartSettlement.swift` | Settle the accepted parts of a saved judgment through their effect owners |

extension AdaptiveMemoryPromoter {
    func applyMeaning(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation {
        guard let meaning = run.interpretation else {
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .unavailable))
        }
        let cognition = AfterTurnPart.cognition.filter { meaning.accepted($0) && run.unsettled($0) }
        if !Task.isCancelled, !cognition.isEmpty {
            if run.factsOnly {
                for part in cognition { await acknowledge(part, run) }
            } else if let context = run.context {
                let saved = await finishInterpretation?(context, run.momentID, cognition) ?? false
                run.applicationFailed = !saved
            } else {
                run.applicationFailed = true
            }
        }
        if let memories = meaning.memories, run.unsettled(.memories), !Task.isCancelled {
            await settleFacts(memories, run)
        }
        if !Task.isCancelled { await applyPromiseParts(meaning, run) }
        if let rejections = meaning.rejections, !rejections.isEmpty {
            Self.whyInterpretation(turn: run.turn.id, session: run.sessionId, surface: run.surface,
                route: TurnEnvelope.current(turn: run.turn, surface: run.surface).replyRoute,
                outcome: "judgment parts remain owed", heldTurn: run.turn, owedParts: AfterTurnPart.allCases.filter { rejections[$0] != nil })
        } else if !Task.isCancelled, let after = await run.momentDoor.moment(run.momentID),
                  AfterTurnPart.allCases.allSatisfy({ after.partProgress[$0]?.settled == true }) {
            do {
                try await recordReflection(meaning, run)
                await run.momentDoor.lived(run.momentID)
            } catch {
                run.applicationFailed = true
                oweRecoveryRepair(run.momentID, cause: "The reflection outcome could not be saved: " + error.localizedDescription, door: run.momentDoor)
            }
        }
        var observation = AdaptiveMemoryObservation(proposals: run.staged,
            extraction: .init(candidates: run.accepted,
                semanticStatus: meaning.accepted(.memories) ? .succeeded : .deferred,
                semanticCandidateCount: run.decisions.count),
            savedCorrectionCount: run.savedCorrections, pendingCorrectionCount: run.pendingCorrections,
            failedCorrectionCount: run.failedCorrections, stagingFailed: run.stagingFailed || run.applicationFailed)
        observation.correctionProfileUnavailable = run.correctionProfileFailure != nil
        observation.interpretation = meaning
        return observation
    }

    func acknowledge(_ part: AfterTurnPart, _ run: MemoryInterpretationRun) async {
        let (door, id) = (run.momentDoor, run.momentID)
        do {
            try await settle { try await door.settlePart(id, part) }
        } catch {
            run.applicationFailed = true
            oweRecoveryRepair(run.momentID, cause: "Could not save \(part.rawValue) settlement: \(error.localizedDescription)", door: run.momentDoor)
        }
    }

    private func settleFacts(_ memories: [MemoryManagerDecision], _ run: MemoryInterpretationRun) async {
        guard run.factsReadable else {
            run.stagingFailed = true
            return
        }
        if run.factsEnabled {
            do {
                if try await promotionPolicyEnabled() {
                    run.decisions = memories
                    await stageFacts(run)
                }
            } catch {
                _ = await unavailablePromotionPolicy(error, surface: run.surface, momentID: run.momentID, basis: nil)
                run.stagingFailed = true
            }
        }
        if !run.stagingFailed, !Task.isCancelled { await acknowledge(.memories, run) }
    }
}
