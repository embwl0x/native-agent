import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `SessionContextRequestBuilder.swift` | `SessionRequestFit.held`: the half-budget boundary the conversation's last request on this route held; fit the already-read replay from it, advancing only past the budget. |

enum SessionRequestFit {
    typealias Handler = @Sendable (TurnContext, ToolCallCodec, [LLMMessage], Int) async throws -> TurnContext

    static func held(_ context: TurnContext, sessionId: String, dataRoot: URL) throws -> (context: TurnContext, anchor: Int) {
        guard let tail = context.historyReplaySpec?.historySnapshot else { return (context, 0) }
        let anchor = tail.boundary(at: context.historyContextWindow) ?? (context.historyMessages.isEmpty ? tail.rowCount : 0)
        let saved = try LLMCallTraceRecorder.readSessionUsage(sessionId: sessionId, model: context.modelId,
            providerID: context.providerId, dataRoot: dataRoot)?.historyContextWindow
        let boundary: Int? = saved != nil && saved == context.historyReplaySpec?.currentUser?.historyIdentity
            ? tail.rowCount : tail.boundary(at: saved)
        guard let held = boundary, held > anchor else { return (context, anchor) }
        return (holding(context, tail, from: held), held)
    }

    static func holding(_ context: TurnContext, _ tail: SessionHistoryTail, from row: Int) -> TurnContext {
        let projected = tail.project(from: row)
        var next = context
        next.historyMessages = projected.messages
        next.historyRowCharacters = projected.rowCharacters
        next.historyContextWindow = projected.contextWindow
        return next
    }
}

extension TurnRunner {
    func fitSessionRequest(_ context: TurnContext, codec: ToolCallCodec, additionalMessages: [LLMMessage] = [],
        window: Int, sessionId: String, surface: String, turn: Turn
    ) async throws -> TurnContext {
        guard context.historyReplaySpec != nil, window > 0 else {
            throw ProviderRoutingError.configurationFailed("This request's replay builder or detected context window is unavailable.")
        }
        let call = LLMCall(turn: turn, surface: surface, purpose: "context_window", session: sessionId)
        func measure(_ context: TurnContext) async throws -> SessionContextMeasurement {
            let request = try ConversationPrefixSeeding.request(context, codec: codec).appending(additionalMessages)
            return try await SessionContextMeasurement.measure(try request.measurement, sessionId: sessionId,
                model: context.modelId, providerID: context.providerId, dataRoot: dataRoot, windowTokens: window, call: call)
        }
        let snapshot = context.historyReplaySpec?.historySnapshot
        let held = try SessionRequestFit.held(context, sessionId: sessionId, dataRoot: dataRoot)
        var next = held.context
        let anchor = held.anchor
        let before = try await measure(next)
        func recordHistory(_ fitted: TurnContext, measurement: SessionContextMeasurement) {
            guard let tail = fitted.historyReplaySpec?.historySnapshot else { return }
            TurnTraceBus.fireFromContext(kind: "context.history.fit", sessionId: sessionId, surface: surface, payload: .object([
                "history.heldRows": .int(Int64(fitted.historyRowCharacters.count)),
                "history.reachedRows": .int(Int64(tail.rowCount - fitted.historyRowCharacters.count)),
                "historyContextWindow": .string(fitted.historyContextWindow),
                "inputTokens": .int(Int64(measurement.tokens)),
                "inputBudgetTokens": .int(Int64(ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: measurement.outputTokens)))
            ]), turn: turn)
        }
        guard before.tokens > ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: before.outputTokens) else {
            recordHistory(next, measurement: before)
            return next
        }
        guard let tail = snapshot else {
            guard context.historyMessages.isEmpty else {
                throw ProviderRoutingError.configurationFailed("This request's admitted history snapshot is unavailable.")
            }
            return context
        }
        let halfBudget = try SessionHistoryTail.halfBudgetCharacters(windowTokens: window, outputTokens: before.outputTokens,
            charactersPerToken: before.charactersPerToken)
        var after = before
        var selected: SessionHistoryTail.Checkpoint?
        let historyCharacters = LLMMessage.inputCharacters(next.historyMessages, system: nil, tools: [])
        let maximumRetained = Double(ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: before.outputTokens))
            * before.charactersPerToken - Double(before.requestCharacters - historyCharacters)
        for checkpoint in tail.fittingCheckpoints(halfBudgetCharacters: halfBudget, maximumRetainedCharacters: maximumRetained,
            after: anchor) {
            next = SessionRequestFit.holding(next, tail, from: checkpoint.row)
            after = try await measure(next)
            selected = checkpoint
            if after.tokens <= ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: after.outputTokens) { break }
        }
        if let selected, let previous = before.previousHistoryContextWindow, previous != next.historyContextWindow {
            TurnTraceBus.fireFromContext(kind: "context.tail.cut", sessionId: sessionId, surface: surface, payload: .object([
                "inputTokensBefore": .int(Int64(before.tokens)), "inputTokensAfter": .int(Int64(after.tokens)),
                "windowTokens": .int(Int64(window)), "outputTokens": .int(Int64(after.outputTokens)),
                "halfBudgetCharacters": .int(Int64(halfBudget)), "checkpointThresholdCharacters": .int(Int64(selected.threshold)),
                "previousTurnStartCharacters": .int(Int64(selected.previousCharacters)),
                "droppedCharacters": .int(Int64(selected.characters)), "transcriptCharacters": .int(Int64(tail.characters)),
                "droppedRows": .int(Int64(selected.row)), "retainedRows": .int(Int64(tail.rowCount - selected.row)),
                "source": .string(after.source)
            ]), turn: turn)
        }
        recordHistory(next, measurement: after)
        return next
    }
}
