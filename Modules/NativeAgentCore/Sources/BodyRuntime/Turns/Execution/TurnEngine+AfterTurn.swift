import Dispatch
import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
// Blueprint: | `TurnEngine+AfterTurn.swift` | Record owed turns with what recall showed them and queue interpretation with sense reads and dispatch count |

extension TurnEngine {
    private struct PendingMemoryPromotion: Sendable {
        let userMessage: String
        let assistantMessage: String
        let toolDispatchCount: Int
        let sessionId: String?
        let surface: String
        let repliedAt: Date?
        let took: String?
        let recalled: ShownRecall?
        let senseReads: SenseTurnReads?
        let bus: TurnTraceBus?
    }

    func deferMemoryPromotion(
        userMessage: String,
        assistantMessage: String,
        toolDispatches: [TurnEngineResult.ToolDispatchRecord],
        sessionId: String?,
        surface: String,
        took: String? = nil,
        recalled: ShownRecall? = nil,
        replied: Bool = true,
        turn: Turn,
        work: ChatTurnWork
    ) -> AfterReply {
        let words = turn.rows.draftRevision?.additions(in: userMessage) ?? userMessage
        let pending = PendingMemoryPromotion(
            userMessage: words, assistantMessage: assistantMessage,
            toolDispatchCount: toolDispatches.count, sessionId: sessionId, surface: surface,
            repliedAt: replied ? Date() : nil, took: took, recalled: recalled, senseReads: work.senseReads, bus: TurnTraceContext.bus)
        let held = afterReply {}
        held.beforeStart { _ = await self.recordMemoryPromotion(pending, turn: turn) }
        return held
    }

    func recordRecoveredCareReply(userMessage: String, assistantMessage: String, sessionId: String, surface: String,
                                  repliedAt: Date?, turn: Turn, work: ChatTurnWork) async throws {
        let pending = PendingMemoryPromotion(userMessage: userMessage, assistantMessage: assistantMessage,
            toolDispatchCount: 0, sessionId: sessionId, surface: surface, repliedAt: repliedAt,
            took: nil, recalled: nil, senseReads: work.senseReads, bus: turnTraceBus)
        guard await recordMemoryPromotion(pending, turn: turn) != nil else {
            throw ChatOrchestrationError.underlying("The saved care reply's moment could not be recorded.")
        }
    }

    private func recordMemoryPromotion(_ pending: PendingMemoryPromotion, turn original: Turn) async -> String? {
        var prepared = original
        var origin = prepared.afterTurnOrigin
        if prepared.rows.draftRevision != nil { origin?.userMessage = pending.userMessage }
        origin?.took = pending.took
        if pending.sessionId == Happening.stream, !prepared.careWakes.isEmpty {
            origin?.careWakes = prepared.careWakes
        }
        prepared.afterTurnOrigin = origin
        let turn = prepared
        let hearing = turn[HeardPromises.self]
        hearing?.judging()
        return await TurnTraceContext.$bus.withValue(pending.bus) {
            await TurnTraceContext.$turnId.withValue(turn.id) {
                let moment = await memoryPromoter?.recordOwedTurn(
                    userMessage: pending.userMessage,
                    assistantMessage: pending.assistantMessage,
                    sessionId: pending.sessionId ?? "swift-turn-engine",
                    surface: pending.surface,
                    standingAgentName: turn.standingBot?.name,
                    repliedAt: pending.repliedAt, recalled: pending.recalled, heardWaits: hearing?.handles, turn: turn)
                if let hearing {
                    if let moment, let memoryPromoter {
                        await memoryPromoter.whenJudged(moment) { await hearing.finish(judgment: true) }
                    } else {
                        await settle { await hearing.finish(judgment: true) }
                    }
                }
                let previous = deferredMemoryPromotion
                let id = UUID()
                deferredMemoryPromotionID = id
                deferredMemoryPromotion = Task { [self] in
                    defer {
                        if deferredMemoryPromotionID == id {
                            deferredMemoryPromotion = nil
                            deferredMemoryPromotionID = nil
                        }
                    }
                    await previous?.value
                    await observeMemoryPromotion(pending, moment: moment, turn: turn)
                }
                return moment
            }
        }
    }

    private func observeMemoryPromotion(_ pending: PendingMemoryPromotion, moment: String?, turn: Turn) async {
        let userMessage = pending.userMessage, assistantMessage = pending.assistantMessage, surface = pending.surface
        let startNs = DispatchTime.now().uptimeNanoseconds
        guard let memoryPromoter else {
            ContextStageTrace.emitStage(
                name: .memoryPromotion,
                elapsedMs: Int64((DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000),
                surface: surface,
                counts: [
                    "userMessageChars": Int64(userMessage.count),
                    "assistantMessageChars": Int64(assistantMessage.count),
                    "stagedProposalCount": 0,
                ],
                flags: [
                    "configured": false,
                    "outcomeReported": false,
                ],
                turn: turn
            )
            return
        }
        let observation = await memoryPromoter.observeTurnWithReport(
            userMessage: userMessage,
            assistantMessage: assistantMessage,
            sessionId: pending.sessionId ?? "swift-turn-engine",
            surface: surface, moment: moment,
            turn: turn, senseReads: pending.senseReads)
        ContextStageTrace.emitStage(
            name: .memoryPromotion,
            elapsedMs: Int64((DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000),
            surface: surface,
            counts: [
                "userMessageChars": Int64(userMessage.count),
                "assistantMessageChars": Int64(assistantMessage.count),
                "stagedProposalCount": Int64(observation.proposals.count),
                "extractedCandidateCount": Int64(observation.extraction.candidates.count),
                "semanticCandidateCount": Int64(observation.extraction.semanticCandidateCount),
                "toolDispatchCount": Int64(pending.toolDispatchCount),
                "savedCorrectionCount": Int64(observation.savedCorrectionCount),
                "pendingCorrectionCount": Int64(observation.pendingCorrectionCount),
                "failedCorrectionCount": Int64(observation.failedCorrectionCount),
            ],
            flags: [
                "configured": true,
                "outcomeReported": true,
            ],
            labels: [
                "semanticExtraction": observation.extraction.semanticStatus.rawValue,
                "interpretationFailure": observation.extraction.failure?.interpretationFailure.rawValue ?? "none",
                "failureReason": observation.extraction.failure?.reason.rawValue ?? "none",
                "recoveryAction": observation.extraction.failure?.recovery ?? "none",
                "memoryModel": observation.extraction.failure?.model ?? "unreported",
                "memorySurface": observation.extraction.failure?.surface ?? "unreported",
            ],
            turn: turn
        )
    }
}
