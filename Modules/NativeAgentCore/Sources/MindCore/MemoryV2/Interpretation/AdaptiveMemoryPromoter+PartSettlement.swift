import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `AdaptiveMemoryPromoter+PartSettlement.swift` | Settle the accepted parts of a saved judgment and the use of what was recalled through their effect owners |

extension AdaptiveMemoryPromoter {
    func applyMeaning(_ run: MemoryInterpretationRun) async -> AdaptiveMemoryObservation {
        guard let meaning = run.interpretation else {
            return AdaptiveMemoryObservation(proposals: [], extraction: .init(candidates: [], semanticStatus: .unavailable))
        }
        for part in meaning.dropped ?? [] where run.unsettled(part) && !Task.isCancelled {
            await acknowledge(part, run)
        }
        let wasMarked = run.moment.partProgress[.leaned]?.settled == true
        let marked = if wasMarked { true } else if !Task.isCancelled { await settleRecalled(meaning, run) } else { false }
        let cognition = AfterTurnPart.cognition.filter { meaning.accepted($0) && run.unsettled($0) }
        if !Task.isCancelled, !cognition.isEmpty {
            if run.factsOnly {
                for part in cognition { await acknowledge(part, run) }
            } else if let context = run.context {
                let saved = await finishInterpretation?(context, run.momentID, cognition) ?? false
                if !saved { run.applicationFailed = true }
            } else {
                run.applicationFailed = true
            }
        }
        if let memories = meaning.memories, run.unsettled(.memories), !Task.isCancelled {
            await settleFacts(memories, run)
        }
        if !Task.isCancelled { await applyPromiseParts(meaning, run) }
        if run.newJudgment != nil, let rejections = meaning.rejections, !rejections.isEmpty {
            Self.whyInterpretation(turn: run.turn.id, session: run.sessionId, surface: run.surface,
                route: TurnEnvelope.current(turn: run.turn, surface: run.surface).replyRoute,
                outcome: "judgment parts remain owed", heldTurn: run.turn, owedParts: rejections,
                recalled: marked ? meaning.recalled : nil)
        } else if marked, !wasMarked, let recalled = meaning.recalled {
            Self.whyInterpretation(turn: run.turn.id, session: run.sessionId, surface: run.surface,
                route: TurnEnvelope.current(turn: run.turn, surface: run.surface).replyRoute,
                outcome: "judged which recalled memories the reply stood on", heldTurn: run.turn, recalled: recalled)
        }
        if meaning.rejections?.isEmpty != false, !Task.isCancelled, let after = await run.momentDoor.moment(run.momentID),
                  AfterTurnPart.allCases.allSatisfy({ after.partProgress[$0]?.settled == true }) {
            do {
                try await recordReflection(meaning, run)
                await run.momentDoor.lived(run.momentID)
            } catch {
                run.applicationFailed = true
                stillOwed(run.momentID, "The reflection outcome could not be saved: " + error.localizedDescription)
            }
        }
        var observation = AdaptiveMemoryObservation(proposals: run.staged,
            extraction: .init(candidates: run.accepted,
                semanticStatus: meaning.accepted(.memories) ? .succeeded : meaning.dropped?.contains(.memories) == true ? .failed : .deferred,
                semanticCandidateCount: run.decisions.count),
            savedCorrectionCount: run.savedCorrections, pendingCorrectionCount: run.pendingCorrections,
            failedCorrectionCount: run.failedCorrections, stagingFailed: run.stagingFailed || run.applicationFailed)
        observation.interpretation = meaning
        return observation
    }

    private func settleRecalled(_ meaning: AfterTurnInterpretation, _ run: MemoryInterpretationRun) async -> Bool {
        guard meaning.accepted(.leaned) else { return false }
        if let recalled = meaning.recalled {
            let (door, id, session, surface) = (run.momentDoor, run.momentID, run.sessionId, run.surface)
            let turn = run.moment.input?.turn?.turnId ?? run.turnId
            do {
                try await settle { try await door.markRecalled(id, turn, session, surface, recalled) }
            } catch {
                run.applicationFailed = true
                stillOwed(id, "Could not save which memories the reply stood on: \(error.localizedDescription)")
                return false
            }
        }
        await acknowledge(.leaned, run)
        return true
    }

    func acknowledge(_ part: AfterTurnPart, _ run: MemoryInterpretationRun) async {
        let (door, id) = (run.momentDoor, run.momentID)
        do {
            try await settle { try await door.settlePart(id, part) }
        } catch {
            run.applicationFailed = true
            stillOwed(run.momentID, "Could not save \(part.rawValue) settlement: \(error.localizedDescription)")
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
