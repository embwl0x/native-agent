import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `SessionContextRequestBuilder.swift` | `SessionRequestFit`: the place this route's last request held in the lineage; fit the already-read replay from it. Price the measured result replacements or whole-turn cut against the accepted prefix before saving handles or advancing the hold |

enum SessionRequestFit {
    struct Warm: Sendable {
        let receipt: LLMCallTraceRecorder.CachedPrefix
        let messages: [LLMMessage]
        let system: String?
        let segments: SystemPromptSegments?
        let tools: [LLMToolSchema]?
        let scope: String?

        func cheaperToKeep(_ original: Fitted, than candidate: Fitted) -> Bool {
            let request = original.request
            let context = request.seed.context
            guard !receipt.expired, receipt.provider == context.providerId, receipt.model == context.modelId,
                  scope == context.historyReplaySpec?.strand?.key, system == request.system,
                  segments == request.segments, tools == request.tools else { return false }
            let sent = original.wire
            guard sent.count > messages.count, sent.starts(with: messages) else { return false }
            let alternative = candidate.wire.dropLast(sent.count - messages.count)
            let same = zip(messages, alternative).prefix { $0 == $1 }.count
            guard same < messages.count else { return false }
            func cost(_ suffix: ArraySlice<LLMMessage>) -> Double {
                let body = suffix.map(\.withoutReasoning)
                let text = LLMMessage.inputCharacters(body, system: nil, tools: [], toolResultContent: providerToolResultContent)
                return Double(text) / receipt.charactersPerToken + Double(LLMMessage.pictureTokens(body, model: receipt.model))
            }
            let prior = cost(messages.dropFirst(same))
            let surviving = min(prior, cost(alternative.dropFirst(same)))
            let invalidated = surviving.rounded(.down) - Double(receipt.uncached)
            let reread = (prior - surviving).rounded(.up)
            guard invalidated > 0 else { return false }
            return receipt.shortWrite ? (invalidated + reread) * 0.1 < invalidated * 1.25 : reread < invalidated
        }
    }

    struct Round: Sendable {
        var additional = ConversationPrefixSeeding.Additional()
        var records: [ToolDispatchRecord] = []
        var warm: Warm?
        var encode: @Sendable ([LLMMessage]) throws -> [LLMMessage] = { $0 }

        func prepare(_ context: TurnContext, _ messages: [LLMMessage], codec: ToolCallCodec) throws -> Fitted {
            var additional = self.additional
            additional.messages = messages
            let request = try ConversationPrefixSeeding.request(context, codec: codec)
            let conversation = request.seed.following(additional)
            return .init(context: context, request: request, conversation: conversation, wire: try encode(conversation))
        }
    }

    struct Fitted: Sendable {
        let context: TurnContext
        let request: ConversationPrefixSeeding.Request
        let conversation: [LLMMessage]
        let wire: [LLMMessage]

        func recordHistory(_ measurement: SessionContextMeasurement, budget: Int, usage: LLMCallTraceRecorder.RouteUsage,
                           sessionId: String, surface: String, turn: Turn, keptWarm: Bool = false) {
            guard let tail = context.historyReplaySpec?.historySnapshot else { return }
            var fields: [String: JSONValue] = [
                "history.heldRows": .int(Int64(context.historyIdentities.count)),
                "history.reachedRows": .int(Int64(tail.rowCount - context.historyIdentities.count)),
                "history.strandConversations": .int(Int64(context.historyReplaySpec?.strand?.conversations.count ?? (tail.rowCount > 0 ? 1 : 0))),
                "historyContextWindow": .string(context.historyContextWindow),
                "inputTokens": .int(Int64(measurement.tokens)),
                "pictureTokens": .int(Int64(measurement.pictureTokens)),
                "charactersPerToken": .double(measurement.charactersPerToken),
                "placeFrom": usage.place?.source ?? .null,
                "densityFrom": usage.density?.source ?? .null,
                "inputBudgetTokens": .int(Int64(budget))
            ]
            if keptWarm { fields["keptWarmResults"] = .bool(true) }
            TurnTraceBus.fireFromContext(kind: "context.history.fit", sessionId: sessionId, surface: surface,
                payload: .object(fields), turn: turn)
        }
    }

    typealias Handler = @Sendable (TurnContext, ToolCallCodec, Round, Int) async throws -> Fitted

    static func held(_ context: TurnContext, usage: LLMCallTraceRecorder.RouteUsage) -> (context: TurnContext, anchor: Int) {
        guard let replay = context.historyReplaySpec, let tail = replay.historySnapshot else { return (context, 0) }
        let anchor = tail.boundary(at: context.historyContextWindow) ?? (context.historyMessages.isEmpty ? tail.rowCount : 0)
        guard let place = heldPlace(replay, tail, usage: usage), place.boundary > anchor else { return (context, anchor) }
        let next = holding(context, tail, from: place.boundary)
        resumed(place, usage: usage, in: tail, replay: replay, window: next.historyContextWindow)
        return (next, place.boundary)
    }

    static func usage(_ replay: SessionReplaySpec?, sessionId: String, model: String, provider: String?,
                      dataRoot: URL) throws -> LLMCallTraceRecorder.RouteUsage {
        func resolve() throws -> LLMCallTraceRecorder.RouteUsage {
            try LLMCallTraceRecorder.routeUsage(sessionIds: (replay?.contributors ?? []).union([sessionId]), model: model,
                providerID: provider, dataRoot: dataRoot)
        }
        guard let replay else { return try resolve() }
        return try replay.hold.usage(model: model, provider: provider, resolving: resolve)
    }

    static func heldPlace(_ replay: SessionReplaySpec, _ tail: SessionHistoryTail,
                          usage: LLMCallTraceRecorder.RouteUsage) -> (row: Int, boundary: Int)? {
        guard let saved = usage.place?.historyContextWindow, let place = HistoryPlace(identity: saved) else { return nil }
        return replay.currentUser?.place.answers(place) == true ? (tail.rowCount, tail.rowCount) : tail.place(at: saved)
    }

    static func resumed(_ place: (row: Int, boundary: Int), usage: LLMCallTraceRecorder.RouteUsage, in tail: SessionHistoryTail,
                        replay: SessionReplaySpec, window: String) {
        guard let saved = usage.place?.historyContextWindow else { return }
        replay.hold.moved(in: tail, from: (place.row, saved), to: (place.boundary, window), cause: "place_inside_an_exchange")
    }

    static func holding(_ context: TurnContext, _ tail: SessionHistoryTail, from row: Int) -> TurnContext {
        let projected = tail.project(from: row)
        var next = context
        next.historyMessages = projected.messages
        next.historyCharacters = projected.characters
        next.historyIdentities = projected.historyIdentities
        next.historyContextWindow = projected.contextWindow
        return next
    }
}

extension TurnRunner {
    func fitSessionRequest(_ context: TurnContext, codec: ToolCallCodec, window: Int, sessionId: String, surface: String,
                           turn: Turn) async throws -> TurnContext {
        try await fitRound(context, codec: codec, round: .init(), window: window, sessionId: sessionId, surface: surface, turn: turn).context
    }

    func fitRound(_ context: TurnContext, codec: ToolCallCodec, round: SessionRequestFit.Round,
        window: Int, sessionId: String, surface: String, turn: Turn
    ) async throws -> SessionRequestFit.Fitted {
        guard context.historyReplaySpec != nil, window > 0 else {
            throw ProviderRoutingError.configurationFailed("This request's replay builder or detected context window is unavailable.")
        }
        let call = LLMCall(turn: turn, surface: surface, purpose: "context_window", session: sessionId)
        let usage = try SessionRequestFit.usage(context.historyReplaySpec, sessionId: sessionId, model: context.modelId,
            provider: context.providerId, dataRoot: dataRoot)
        let messages = round.additional.messages
        func measure(_ prepared: SessionRequestFit.Fitted) async throws -> SessionContextMeasurement {
            let layout = try prepared.request.measurement(of: prepared.wire.map(\.withoutReasoning))
            return try await SessionContextMeasurement.measure(layout, usage: usage,
                model: context.modelId, providerID: context.providerId, dataRoot: dataRoot, call: call)
        }
        func budget(_ size: SessionContextMeasurement) -> Int {
            ContextBudgetPolicy.inputTokens(windowTokens: window, outputTokens: size.outputTokens)
        }
        let snapshot = context.historyReplaySpec?.historySnapshot
        let held = SessionRequestFit.held(context, usage: usage)
        let anchor = held.anchor
        let original = try round.prepare(held.context, messages, codec: codec)
        let before = try await measure(original)
        guard before.tokens > budget(before) else {
            original.recordHistory(before, budget: budget(before), usage: usage, sessionId: sessionId, surface: surface, turn: turn)
            return original
        }
        func target(_ size: SessionContextMeasurement) throws -> Int {
            let excess = (Double(size.tokens) - Double(budget(size)) * 0.9) * size.charactersPerToken
            guard let characters = Int(exactly: excess.rounded(.up)) else {
                throw ProviderRoutingError.configurationFailed("The request's result replacement size is not representable.")
            }
            return characters
        }
        func checkpoints(for size: SessionContextMeasurement) throws -> (Int, ArraySlice<SessionHistoryTail.Checkpoint>) {
            guard let tail = snapshot else {
                guard context.historyMessages.isEmpty else {
                    throw ProviderRoutingError.configurationFailed("This request's admitted history snapshot is unavailable.")
                }
                return (0, [])
            }
            let half = try SessionHistoryTail.halfBudgetCharacters(windowTokens: window, outputTokens: size.outputTokens,
                charactersPerToken: size.charactersPerToken)
            let maximum = Double(budget(size) - size.pictureTokens)
                * size.charactersPerToken - Double(size.requestCharacters - size.renderedCharacters)
            return (half, tail.fittingCheckpoints(halfBudgetCharacters: half, maximumRetainedCharacters: maximum, after: anchor))
        }
        let priorWindow = held.context.historyContextWindow
        let release = try target(before)
        var available = TurnToolResultPointers.UsedResults(original: messages)
        while true {
            available = try await TurnToolResultPointers.usedResults(in: available, releasing: release, dataRoot: dataRoot,
                                                                records: round.records, turn: turn)
            var plan = available, candidate = original
            var intact = before, fitted = before
            var halfBudget = 0
            var candidates: ArraySlice<SessionHistoryTail.Checkpoint> = []
            var selected: SessionHistoryTail.Checkpoint?
            if !plan.replacements.isEmpty {
                candidate = try round.prepare(held.context, plan.messages, codec: codec)
                fitted = try await measure(candidate)
            }
            if fitted.tokens > budget(fitted) {
                (halfBudget, candidates) = try checkpoints(for: fitted)
                if let tail = snapshot {
                    for checkpoint in candidates {
                        let next = SessionRequestFit.holding(held.context, tail, from: checkpoint.row)
                        selected = checkpoint
                        candidate = try round.prepare(next, messages, codec: codec)
                        intact = try await measure(candidate)
                        fitted = intact
                        if intact.tokens <= budget(intact) {
                            plan = .init(original: messages)
                            break
                        }
                        plan = try available.limited(to: target(intact))
                        if !plan.replacements.isEmpty {
                            candidate = try round.prepare(next, plan.messages, codec: codec)
                            fitted = try await measure(candidate)
                            if fitted.tokens <= budget(fitted) { break }
                        }
                    }
                }
            }
            if let warm = round.warm, priorWindow == context.historyContextWindow,
               before.tokens <= ContextBudgetPolicy.physicalInputTokens(windowTokens: window, outputTokens: before.outputTokens) {
                if warm.cheaperToKeep(original, than: candidate) {
                    TurnToolResultPointers.record(replaced: 0, unsaved: available.unsaved, before: before, after: before, window: window,
                        sessionID: sessionId, surface: surface, turn: turn)
                    original.recordHistory(before, budget: budget(before), usage: usage, sessionId: sessionId, surface: surface, turn: turn, keptWarm: true)
                    return original
                }
            }
            let replaced = plan.replacements.count
            let saved = try await available.saving(first: replaced, for: turn)
            if saved.unsaved > available.unsaved {
                available = saved
                continue
            }
            TurnToolResultPointers.record(replaced: replaced, unsaved: saved.unsaved, before: intact, after: fitted, window: window,
                sessionID: sessionId, surface: surface, turn: turn)
            if let tail = snapshot, let selected, let total = candidates.last?.characters {
                var work = original.wire.suffix(messages.count).map(\.withoutReasoning)
                if !round.additional.opening.isEmpty {
                    work.insert(LLMMessage(role: .user, content: round.additional.opening), at: 0)
                }
                context.historyReplaySpec?.hold.moved(in: tail, from: (anchor, priorWindow), to: (selected.row, candidate.context.historyContextWindow),
                    cause: "over_budget", fields: [
                        "inputTokensBefore": .int(Int64(before.tokens)), "inputTokensAfter": .int(Int64(fitted.tokens)),
                        "inputBudgetTokens": .int(Int64(budget(before))),
                        "windowTokens": .int(Int64(window)), "outputTokens": .int(Int64(fitted.outputTokens)),
                        "halfBudgetCharacters": .int(Int64(halfBudget)), "checkpointThresholdCharacters": .int(Int64(selected.threshold)),
                        "previousTurnStartCharacters": .int(Int64(selected.previousCharacters)),
                        "routeHeldPlace": .bool(usage.place != nil),
                        "historyCharacters": .int(Int64(before.renderedCharacters)),
                        "workCharacters": .int(Int64(LLMMessage.inputCharacters(work, system: nil, tools: []))),
                        "requestCharacters": .int(Int64(before.requestCharacters)), "pictureTokens": .int(Int64(before.pictureTokens)),
                        "droppedCharacters": .int(Int64(selected.characters)), "transcriptCharacters": .int(Int64(total)),
                        "source": .string(fitted.source)
                    ])
            }
            candidate.recordHistory(fitted, budget: budget(fitted), usage: usage, sessionId: sessionId, surface: surface, turn: turn)
            return candidate
        }
    }
}

extension LLMCallTraceRecorder.SessionUsageReceipt {
    var source: JSONValue {
        .object(["conversation": conversation.map(JSONValue.string) ?? .null,
                 "recordedAtEpochMicros": recordedAtEpochMicros.map(JSONValue.int) ?? .null])
    }
}
