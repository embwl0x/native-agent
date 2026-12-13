import Dispatch
import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import MindCore
// Blueprint: | `TurnEngine+AfterTurn.swift` | `TurnEngine`; Owed recording before retained interpretation |

extension TurnEngine {
    private struct PendingMemoryPromotion {
        let userMessage: String
        let assistantMessage: String
        let toolDispatches: [TurnEngineResult.ToolDispatchRecord]
        let sessionId: String?
        let surface: String
        let repliedAt: Date?
        let took: String?
        let turn: Turn
        let work: ChatTurnWork
        let bus: TurnTraceBus?
    }

    func deferMemoryPromotion(
        userMessage: String,
        assistantMessage: String,
        toolDispatches: [TurnEngineResult.ToolDispatchRecord],
        sessionId: String?,
        surface: String,
        took: String? = nil,
        replied: Bool = true,
        turn: Turn,
    work: ChatTurnWork) -> AfterReply {
        let pending = PendingMemoryPromotion(
            userMessage: userMessage, assistantMessage: assistantMessage,
            toolDispatches: toolDispatches, sessionId: sessionId, surface: surface,
            repliedAt: replied ? Date() : nil, took: took, turn: turn, work: work, bus: TurnTraceContext.bus)
        let held = afterReply {}
        held.beforeStart { _ = await self.recordMemoryPromotion(pending) }
        return held
    }

    func recordRecoveredCareReply(userMessage: String, assistantMessage: String, sessionId: String, surface: String,
                                  repliedAt: Date?, turn: Turn, work: ChatTurnWork) async throws {
        let pending = PendingMemoryPromotion(userMessage: userMessage, assistantMessage: assistantMessage,
            toolDispatches: [], sessionId: sessionId, surface: surface, repliedAt: repliedAt,
            took: nil, turn: turn, work: work, bus: turnTraceBus)
        guard await recordMemoryPromotion(pending) != nil else {
            throw ChatOrchestrationError.underlying("The saved care reply's moment could not be recorded.")
        }
    }

    private func recordMemoryPromotion(_ pending: PendingMemoryPromotion) async -> String? {
        let turn = TurnTraceBus.releasingDispatchCoverage(pending.turn)
        let work = pending.work
        var origin = turn.afterTurnOrigin
        origin?.took = pending.took
        if pending.sessionId == Happening.stream, !turn.careWakes.isEmpty {
            origin?.careWakes = turn.careWakes
        }
        let recordedOrigin = origin
        return await TurnTraceContext.$bus.withValue(pending.bus) {
        await TurnTraceContext.$turnId.withValue(pending.turn.id) {
        await holding(turn.with(\.afterTurnOrigin, recordedOrigin)) { turn in
        await holding(work.with(\.senseReads, pending.work.senseReads)) { work in
        await holding(turn.with(\.standingBot, pending.turn.standingBot)) { turn in
            let moment = await memoryPromoter?.recordOwedTurn(
                userMessage: pending.userMessage,
                assistantMessage: pending.assistantMessage,
                sessionId: pending.sessionId ?? "swift-turn-engine",
                surface: pending.surface,
                standingAgentName: pending.turn.standingBot?.name,
                repliedAt: pending.repliedAt, turn: turn)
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
                await observeMemoryPromotion(
                    userMessage: pending.userMessage,
                    assistantMessage: pending.assistantMessage,
                    toolDispatches: pending.toolDispatches,
                    sessionId: pending.sessionId,
                    surface: pending.surface,
                 turn: turn,work: work)
            }
            return moment
        }
        }
        }
        }
        }
    }

    func observeMemoryPromotion(
        userMessage: String,
        assistantMessage: String,
        toolDispatches: [TurnEngineResult.ToolDispatchRecord] = [],
        sessionId: String?,
        surface: String = "chat",
        turn: Turn,
    work: ChatTurnWork) async {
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
            sessionId: sessionId ?? "swift-turn-engine",
            surface: surface,
            turn: turn, senseReads: work.senseReads)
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
                "toolDispatchCount": Int64(toolDispatches.count),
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
