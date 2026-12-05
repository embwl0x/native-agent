import Dispatch
import Foundation
import NativeAgentCore
import MindCore
// Blueprint: | `SwiftNativeTurnEngine+ContextAttention.swift` | Read attention evidence and admit recall for the context build |

extension SwiftNativeTurnEngine {
    func readAttentionAndRecallGate(_ gathering: ContextGathering, surface: String, recentTurns: [String], turn: Turn) async throws
        -> (semanticQuery: String, queryEmbeddingTicket: ContextQueryEmbeddingTicket?, attention: AttentionInputs, suppressActiveIntent: Bool,
            contextFlowMode: ContextFlowMode, crossSessionRecall: Bool) {
        let queryMessage = gathering.queryMessage, turnBudget = gathering.turnBudget
        let embeddingStartNs = DispatchTime.now().uptimeNanoseconds
        let semanticQuery = SessionHistoryPromptRenderer.semanticRecallQuery(
            userMessage: queryMessage, recentTurns: recentTurns
        )
        gathering.trace.setCount("contextFlow.semanticQueryChars", semanticQuery.count)
        // Read follow-up queries in their own words rather than merging their relevance evidence.
        let queryEmbeddingTicket = gathering.rehearsing ? nil : await contextFlow?.beginQueryEmbedding(
            semanticQuery, incoming: (turn: turn, ownWords: semanticQuery == queryMessage ? nil : queryMessage)
        )
        let attentionStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.queryEmbeddingStart, since: embeddingStartNs, until: attentionStartNs, of: .contextBase)
        let attention = gathering.rehearsing ? AttentionInputs() : try resolvedAttentionInputs(now: clock(), message: queryMessage, trace: &gathering.trace)
        let modeStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.contextFlowAttention, since: attentionStartNs, until: modeStartNs, of: .contextBase)
        // Work context remains query-selectable without coloring unrelated turns.
        let suppressActiveIntent = ContextSurface(rawValue: surface) == .workshop
            || attention.residentWorkIntent
        let contextFlowMode: ContextFlowMode
        do { contextFlowMode = try await contextFlow?.contextFlowMode() ?? .off }
        catch { throw TurnEngineError.contextLoadFailed(underlying: error) }
        gathering.trace.record(.contextFlowMode, since: modeStartNs, of: .contextBase)
        gathering.trace.setFlag("budget.packetDerived", turnBudget.isDerived)
        let gateStartNs = DispatchTime.now().uptimeNanoseconds
        // A turn an untrusted contact steers recalls none of the user's memories or facts about the user on its own.
        let crossSessionRecall = try allowsCrossSessionRecall(turn)
        gathering.trace.record(.recallGate, since: gateStartNs, of: .contextBase)
        return (semanticQuery, queryEmbeddingTicket, attention, suppressActiveIntent, contextFlowMode, crossSessionRecall)
    }

    struct AttentionInputs {
        var unresolvedQuestion: String?
        var activeTask: String?
        var goal: String?
        var residentWorkIntent = false
        var cognitiveActivation: [ContextAtomID: Double] = [:]
        var suppressedAtomIDs: Set<ContextAtomID> = []
    }
    private func resolvedAttentionInputs(now: Date, message: String, trace: inout ContextStageTrace) throws -> AttentionInputs {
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
        let attentionTermCount = signals.terms.keys.filter { !$0.isEmpty }.count
        inputs.unresolvedQuestion = Self.nonEmpty(signals.unresolvedQuestion)
        inputs.activeTask = Self.nonEmpty(signals.activeTask)
        inputs.goal = Self.nonEmpty(signals.goal)
        inputs.residentWorkIntent = signals.residentWorkIntent

        // The app maps memory record IDs to owned atoms; absent mapping drops only memory activation, preserving terms and intent.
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
        trace.setCount("contextFlow.attentionTerms", attentionTermCount)
        trace.setCount("contextFlow.attentionActivation", inputs.cognitiveActivation.count)
        return inputs
    }
    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
