import Dispatch
import Foundation
import NativeAgentCore
import MindCore
// Blueprint: | `TurnEngine+ContextAttention.swift` | Admit recall, ask the memories for the message's words (a message that points back at the last exchange is asked with it, once the conversation is read) and read attention evidence for the context build |

extension TurnEngine {
    func admitRecall(_ gathering: ContextGathering, turn: Turn) throws -> Bool {
        let gateStartNs = DispatchTime.now().uptimeNanoseconds
        let crossSessionRecall = try allowsCrossSessionRecall(turn)
        gathering.trace.record(.recallGate, since: gateStartNs, of: .contextBase)
        return crossSessionRecall
    }

    func askMemories(_ gathering: ContextGathering, after recentTurns: [String], crossSessionRecall: Bool, turn: Turn) async
        -> (query: String, ticket: ContextQueryEmbeddingTicket?) {
        let embeddingStartNs = DispatchTime.now().uptimeNanoseconds
        let recallWords = gathering.recallSubject ?? gathering.queryMessage
        let semanticQuery = SessionHistoryPromptRenderer.semanticRecallQuery(
            userMessage: recallWords, recentTurns: gathering.recallSubject == nil ? recentTurns : []
        )
        gathering.trace.setCount("contextFlow.semanticQueryChars", semanticQuery.count)
        let ticket = !crossSessionRecall ? nil : await contextFlow?.beginQueryEmbedding(
            semanticQuery, incoming: (turn: turn, ownWords: semanticQuery == recallWords ? nil : recallWords)
        )
        gathering.trace.record(.queryEmbeddingStart, since: embeddingStartNs, of: .contextBase)
        return (semanticQuery, ticket)
    }

    func readAttention(_ gathering: ContextGathering, surface: String, sessionID: String?) async throws
        -> (attention: AttentionInputs, suppressActiveIntent: Bool, contextFlowMode: ContextFlowMode) {
        let queryMessage = gathering.queryMessage, turnBudget = gathering.turnBudget
        let attentionStartNs = DispatchTime.now().uptimeNanoseconds
        let attention = try resolvedAttentionInputs(
            now: clock(), sessionID: sessionID, message: queryMessage, trace: &gathering.trace)
        let modeStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.contextFlowAttention, since: attentionStartNs, until: modeStartNs, of: .contextBase)
        let suppressActiveIntent = ContextSurface(rawValue: surface) == .workshop
            || attention.residentWorkIntent
        let contextFlowMode: ContextFlowMode
        do { contextFlowMode = try await contextFlow?.contextFlowMode() ?? .off }
        catch { throw TurnEngineError.contextLoadFailed(underlying: error) }
        gathering.trace.record(.contextFlowMode, since: modeStartNs, of: .contextBase)
        gathering.trace.setFlag("budget.packetDerived", turnBudget.isDerived)
        return (attention, suppressActiveIntent, contextFlowMode)
    }

    struct AttentionInputs {
        var unresolvedQuestion: String?
        var activeTask: String?
        var goal: String?
        var residentWorkIntent = false
        var cognitiveActivation: [ContextAtomID: Double] = [:]
        var suppressedAtomIDs: Set<ContextAtomID> = []
    }
    private func resolvedAttentionInputs(now: Date, sessionID: String?, message: String,
                                         trace: inout ContextStageTrace) throws -> AttentionInputs {
        try Task.checkCancellation()
        guard let cognitiveRuntime else { return AttentionInputs() }
        let signals = cognitiveRuntime.attentionSignals(at: now)
        try Task.checkCancellation()
        guard let signals, !signals.isEmpty else {
            trace.setFlag("contextFlow.attentionPresent", false)
            return AttentionInputs()
        }
        trace.setFlag("contextFlow.attentionPresent", true)

        var inputs = AttentionInputs()
        if let sessionID, signals.completionWindow?.sessionID == sessionID {
            inputs.unresolvedQuestion = Self.nonEmpty(signals.unresolvedQuestion)
        }
        inputs.activeTask = Self.nonEmpty(signals.activeTask)
        inputs.goal = Self.nonEmpty(signals.goal)
        inputs.residentWorkIntent = signals.residentWorkIntent

        if let memoryAtomTranslator {
            for (recordID, weight) in signals.memoryActivation {
                guard let atomID = memoryAtomTranslator(recordID) else { continue }
                inputs.cognitiveActivation[atomID] = max(
                    inputs.cognitiveActivation[atomID] ?? 0, weight
                )
            }
            for recordID in signals.suppressedMemoryRecordIDs(for: message) {
                if let atomID = memoryAtomTranslator(recordID) {
                    inputs.suppressedAtomIDs.insert(atomID)
                }
            }
        }
        trace.setCount("contextFlow.attentionActivation", inputs.cognitiveActivation.count)
        return inputs
    }
    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
