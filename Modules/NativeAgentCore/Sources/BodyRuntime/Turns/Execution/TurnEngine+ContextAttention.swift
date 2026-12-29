import Dispatch
import Foundation
import NativeAgentCore
import MindCore
// Blueprint: | `TurnEngine+ContextAttention.swift` | Admit recall, ask the memories for the message's own words and read attention evidence for the context build |

extension TurnEngine {
    func admitRecall(_ gathering: ContextGathering, turn: Turn) throws -> Bool {
        let gateStartNs = DispatchTime.now().uptimeNanoseconds
        let crossSessionRecall = try allowsCrossSessionRecall(turn)
        gathering.trace.record(.recallGate, since: gateStartNs, of: .contextBase)
        return crossSessionRecall
    }

    func askMemories(_ gathering: ContextGathering, crossSessionRecall: Bool, turn: Turn) async
        -> (query: String, ticket: ContextQueryEmbeddingTicket?) {
        let embeddingStartNs = DispatchTime.now().uptimeNanoseconds
        let semanticQuery = gathering.recallSubject ?? gathering.queryMessage
        gathering.trace.setCount("contextFlow.semanticQueryChars", semanticQuery.count)
        let ticket = !crossSessionRecall ? nil : await contextFlow?.beginQueryEmbedding(semanticQuery, incoming: turn)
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
        var sourceActivation: [ContextSourceID: Double] = [:]
        var suppressedSourceIDs: Set<ContextSourceID> = []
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

        for (recordID, weight) in signals.memoryActivation {
            let source = MemoryContext.source(ofRecord: recordID)
            inputs.sourceActivation[source] = max(inputs.sourceActivation[source] ?? 0, weight)
        }
        inputs.suppressedSourceIDs = Set(signals.suppressedMemoryRecordIDs(for: message).map(MemoryContext.source(ofRecord:)))
        trace.setCount("contextFlow.attentionActivation", inputs.sourceActivation.count)
        return inputs
    }
    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
