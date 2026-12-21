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
        guard let replay = context.historyReplaySpec, let tail = replay.historySnapshot else { return (context, 0) }
        let anchor = tail.boundary(at: context.historyContextWindow) ?? (context.historyMessages.isEmpty ? tail.rowCount : 0)
        let boundary: Int?
        if let resolved = replay.heldBoundary { boundary = try resolved.get() }
        else { boundary = try heldRow(replay, tail, sessionId: sessionId, model: context.modelId, provider: context.providerId, dataRoot: dataRoot) }
        guard let held = boundary, held > anchor else { return (context, anchor) }
        return (holding(context, tail, from: held), held)
    }

    static func heldRow(_ replay: SessionReplaySpec, _ tail: SessionHistoryTail, sessionId: String, model: String, provider: String?,
                        dataRoot: URL) throws -> Int? {
        let saved = try Set((replay.strand?.conversations ?? []) + [sessionId]).compactMap {
            try LLMCallTraceRecorder.readSessionUsage(sessionId: $0, model: model, providerID: provider, dataRoot: dataRoot)
        }.max { ($0.recordedAtEpochMicros ?? 0) < ($1.recordedAtEpochMicros ?? 0) }?.historyContextWindow
        return saved != nil && saved == replay.currentUser?.historyIdentity ? tail.rowCount : tail.boundary(at: saved)
    }

    static func holding(_ context: TurnContext, _ tail: SessionHistoryTail, from row: Int) -> TurnContext {
        let projected = tail.project(from: row)
        var next = context
        next.historyMessages = projected.messages
        next.historyIdentities = projected.historyIdentities
        next.historyContextWindow = projected.contextWindow
        next.historyReplaySpec = next.historyReplaySpec?.carrying(projected.historyIdentities, retaining: tail.runs(from: row))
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
                model: context.modelId, providerID: context.providerId, dataRoot: dataRoot, call: call)
        }
        let snapshot = context.historyReplaySpec?.historySnapshot
        let held = try SessionRequestFit.held(context, sessionId: sessionId, dataRoot: dataRoot)
        var next = held.context
        let anchor = held.anchor
        let before = try await measure(next)
        func recordHistory(_ fitted: TurnContext, measurement: SessionContextMeasurement) {
            guard let tail = fitted.historyReplaySpec?.historySnapshot else { return }
            var fields: [String: JSONValue] = [
                "history.heldRows": .int(Int64(fitted.historyIdentities.count)),
                "history.reachedRows": .int(Int64(tail.rowCount - fitted.historyIdentities.count)),
                "history.strandConversations": .int(Int64(fitted.historyReplaySpec?.strand?.conversations.count ?? (tail.rowCount > 0 ? 1 : 0))),
                "historyContextWindow": .string(fitted.historyContextWindow),
                "inputTokens": .int(Int64(measurement.tokens)),
                "inputBudgetTokens": .int(Int64(ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: measurement.outputTokens)))
            ]
            if let totals = fitted.historyReplaySpec?.historyLeads?.totals {
                fields["history.leadRenders"] = .int(totals.renders)
                fields["history.leadReuses"] = .int(totals.reuses)
                fields["history.leadRenderUs"] = .int(totals.renderUs)
            }
            TurnTraceBus.fireFromContext(kind: "context.history.fit", sessionId: sessionId, surface: surface,
                payload: .object(fields), turn: turn)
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
        let maximumRetained = Double(ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: before.outputTokens))
            * before.charactersPerToken - Double(before.requestCharacters - before.renderedCharacters)
        let candidates = tail.fittingCheckpoints(halfBudgetCharacters: halfBudget, maximumRetainedCharacters: maximumRetained,
            after: anchor)
        for checkpoint in candidates {
            next = SessionRequestFit.holding(next, tail, from: checkpoint.row)
            after = try await measure(next)
            selected = checkpoint
            if after.tokens <= ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: after.outputTokens) { break }
        }
        if let selected, let total = candidates.last?.characters, let previous = before.previousHistoryContextWindow,
           previous != next.historyContextWindow {
            TurnTraceBus.fireFromContext(kind: "context.tail.cut", sessionId: sessionId, surface: surface, payload: .object([
                "inputTokensBefore": .int(Int64(before.tokens)), "inputTokensAfter": .int(Int64(after.tokens)),
                "windowTokens": .int(Int64(window)), "outputTokens": .int(Int64(after.outputTokens)),
                "halfBudgetCharacters": .int(Int64(halfBudget)), "checkpointThresholdCharacters": .int(Int64(selected.threshold)),
                "previousTurnStartCharacters": .int(Int64(selected.previousCharacters)),
                "droppedCharacters": .int(Int64(selected.characters)), "transcriptCharacters": .int(Int64(total)),
                "droppedRows": .int(Int64(selected.row)), "retainedRows": .int(Int64(tail.rowCount - selected.row)),
                "source": .string(after.source)
            ]), turn: turn)
        }
        recordHistory(next, measurement: after)
        return next
    }
}
