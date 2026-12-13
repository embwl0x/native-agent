import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import SenseCore
import DeskCore
// Blueprint: | `TurnRunner+StandingBotModel.swift` | Helper rounds consume the shared model stream and keep the helper's condition, budget, waiting state and final answer round |

extension TurnRunner {
    func standingBotExecution(
        _ bot: BotDefinition, choice: ProviderTurnChoice, progress: TurnEventSink?, run: String, deliverySurface: String,
        execution: ChatTurnExecution, schemas: [LLMToolSchema], offeredTools: Set<String>, codec: ToolCallCodec, providerNames: ProviderToolNameMap,
        windowTokens: Int, context: TurnContext, seed: ConversationPrefixSeeding.Seed,
        system: String, dispatcher: any ToolDispatchClient, cancelFlagPath: URL,
        turn: Turn, call: LLMCall, work: ChatTurnWork
    ) async -> BotTurnReply {
        func publish(_ text: String) async {
            self.liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run, .delta(text))
            await progress?(.delta(text))
        }
        func decode(_ text: String, _ streamed: [LLMStreamToolCall], markupCalls: [ParsedToolCall]?) throws -> [ParsedToolCall] {
            let parsed = try streamed.compactMap { try codec.decode($0) }
            let calls = try markupCalls ?? codec.roundCalls(streamed: parsed, text: text, schemas: schemas, turn: turn)
            return try calls.map { call in
                guard call.undeclaredKeys.isEmpty else {
                    throw LLMError.providerError(message: "streamed tool batch contains invalid object arguments")
                }
                var named = ParsedToolCall(id: call.id.isEmpty ? UUID().uuidString : call.id,
                    name: providerNames.internalName(forProviderName: call.name), input: call.input)
                named.declarationFailure = call.declarationFailure
                return named
            }
        }
        var messages = seed.messages
        var previousContext = context, previousSeed = seed
        var output = ""
        var round = ModelRoundKernel.Stream()
        var outcome = BotTurnReply(reply: "", model: choice.model)
        var correctedCall = false
        let marker = codec == .textMarkers ? TextMarkerCodec(schemas: schemas, turnActiveTools: offeredTools, turn: turn) : nil
        let judgesCondition = work.botOptions.conditionSessionID == bot.sessionID
        do {
            rounds: while true {
                try Task.checkCancellation()
                LocalToolImage.boundConversation(&messages)
                let records = execution.toolRecords
                let additional = try ConversationPrefixSeeding.additionalMessages(in: messages, after: previousSeed)
                let encoded = try codec.providerMessages(additional, records: records, schemas: schemas, turn: turn)
                let heldWindow = previousContext.historyContextWindow
                previousContext = try await fitSessionRequest(previousContext, codec: codec, additionalMessages: encoded, window: windowTokens,
                    sessionId: bot.sessionID, surface: "bot", turn: turn)
                let request = try ConversationPrefixSeeding.request(previousContext, codec: codec).appending(additional)
                previousSeed = request.seed
                if previousContext.historyContextWindow != heldWindow {
                    call.prefixMeasurement?.set(ConversationPrefixSeeding.telemetry(previousSeed,
                        toolSchemaFingerprint: TurnEngine.toolSchemaFingerprint(schemas)))
                }
                let tools = codec.requestTools(providerNames.schemas)
                let fitted = try await ModelRoundKernel.fitAndMeasure(request.messages, codec: codec, records: records,
                    context: previousContext, system: system, tools: tools, window: windowTokens, root: dataRoot,
                    surface: "bot", session: bot.sessionID, owner: bot.sessionID, turn: turn, call: call)
                messages = fitted.conversation
                round = ModelRoundKernel.Stream()
                round.reasoningCharacters = fitted.reasoningCharacters
                var calls: [LLMStreamToolCall] = []
                var boundary: LLMToolBoundaryReason?
                try await ModelRoundKernel.streamRound(llm: llm, messages: fitted.wire, system: system,
                    model: choice.model, schemas: providerNames.schemas, call: call.with(\.currentUserIndex, previousSeed.currentUserIndex)
                        .with(\.sealedMessageCount, SessionHistoryMessages.sealedCount(previousSeed.context)),
                    codec: codec, round: round, stop: nil) { event, safe in
                    switch event {
                    case .textDelta: if !judgesCondition, !safe.isEmpty { await publish(safe) }
                    case .toolCall(let call): calls.append(call)
                    case .toolBoundary(let reason): boundary = boundary ?? reason
                    case .keepAlive, .callInput, .replyTextSettled: break
                    }
                }
                var prose = round.visiblePartial(codec)
                let tail = round.visibleTail(codec)
                if !judgesCondition, !tail.isEmpty { await publish(tail) }
                let markup = boundary == nil && calls.isEmpty
                    ? try codec.nativeMarkupCalls(in: round.iterAccumulated, schemas: schemas, turn: turn) : nil
                let violation = try boundary == nil
                    ? markup?.violation ?? marker?.malformedCall(in: round.iterAccumulated, resolvesTextCall: { _ in false }) : nil
                if let violation {
                    if !judgesCondition, !prose.isEmpty {
                        if !output.isEmpty { output += "\n\n" }
                        output += prose
                    }
                    if correctedCall {
                        outcome.status = .failed
                        outcome.detail = "The helper repeated malformed tool-call text after a format correction."
                        break
                    }
                    correctedCall = true
                    TurnObservation.apply(.malformedCall(why: violation.modelFeedback), kept: judgesCondition ? "" : prose,
                                          to: &messages, surface: "bot", turn: turn)
                    continue
                }
                let decoded = try boundary == nil ? decode(round.iterAccumulated, calls, markupCalls: markup?.calls) : []
                correctedCall = false
                if judgesCondition, boundary == nil, decoded.isEmpty {
                    do {
                        let result = try JSONDecoder().decode(JobResult.self, from: Data(prose.utf8))
                        prose = result.reply
                        outcome.conditionMet = result.conditionMet
                    } catch {
                        outcome.status = .failed
                        outcome.detail = """
                            The helper's condition result could not be decoded: \(error). Repair its structured reply before judging the condition.
                            """
                    }
                }
                if !output.isEmpty && !prose.isEmpty { output += "\n\n" }
                output += prose
                outcome.finalAnswer = prose
                let roundText = markup == nil ? round.iterAccumulated : prose
                round.iterAccumulated = ""
                if let boundary {
                    outcome.status = .failed
                    outcome.detail = "The reply is incomplete (\(boundary.rawValue)); no calls from this round were dispatched."
                    break
                }
                if decoded.isEmpty { break }
                var blocks: [LLMContentBlock] = []
                var images: [LLMContentBlock] = []
                let imageRound = LocalToolImage.Round()
                var active = turn
                let carries = HeldSends.Carries(turn: &active)
                defer { carries.finish() }
                for call in decoded {
                    try Task.checkCancellation()
                    let (record, block, pixels) = try await dispatchStandingBotCall(call, bot: bot, run: run, imageRound: imageRound,
                        providerNames: providerNames, dispatcher: dispatcher, execution: execution, progress: progress,
                        turn: active, work: work)
                    let result = record.result
                    blocks.append(block)
                    images += pixels
                    if TurnEngine.dispatchCancelSignalled(cancelFlagPath) { throw CancellationError() }
                    if ChatToolOutcome.isWaitingApproval(result) || execution.waitingForApproval {
                        outcome = BotTurnReply(reply: "", status: .waitingForApproval, approvalID: execution.pendingApprovalID)
                        break
                    }
                    if ToolResult(result).isWaitingInteraction || execution.waitingInteraction != nil {
                        outcome = BotTurnReply(reply: "", status: .waitingOnPerson)
                        break
                    }
                    if !judgesCondition, let closing = TurnEngine.closingWords(for: decoded, result: result) {
                        let delta = output.isEmpty || closing.isEmpty ? closing : "\n\n" + closing
                        output += delta
                        outcome.finalAnswer = closing
                        await publish(delta)
                        break rounds
                    }
                }
                if outcome.status != .completed { break }
                let prepared = decoded.map { ParsedToolCall(id: $0.id,
                    name: providerNames.providerName(forInternalName: $0.name) ?? $0.name, input: $0.input) }
                messages += [try ToolCallCodec.assistantMessage(prose: [.text(roundText)], calls: prepared,
                    pairedIDs: decoded.map(\.id), markerCodec: marker),
                    LLMMessage(role: .user, content: blocks + images)]
            }
        } catch {
            let spent = error as? TurnTokenBudget.Spent
            let stopped = Task.isCancelled || error is CancellationError || spent != nil
            outcome.status = !stopped ? .failed : ChatCancelFlag.interruptedForRestart(cancelFlagPath) ? .interrupted : .stopped
            outcome.detail = spent?.errorDescription ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            output += round.visiblePartial(codec)
        }
        outcome.reply = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if judgesCondition, !output.isEmpty { await publish(output) }
        outcome.model = choice.model
        return outcome
    }

    private struct JobResult: Decodable {
        let reply: String
        let conditionMet: Bool?
        enum CodingKeys: String, CodingKey { case reply; case conditionMet = "condition_met" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            reply = try c.decode(String.self, forKey: .reply)
            guard c.contains(.conditionMet) else {
                throw DecodingError.keyNotFound(CodingKeys.conditionMet,
                    .init(codingPath: decoder.codingPath, debugDescription: "The job result requires condition_met (boolean or null)."))
            }
            conditionMet = try c.decodeIfPresent(Bool.self, forKey: .conditionMet)
        }
    }
}
