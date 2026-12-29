import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import SenseCore
import DeskCore
// Blueprint: | `TurnRunner+StandingBotModel.swift` | Helper rounds, budget and stop boundaries, validated reports and action-free correction |

extension TurnRunner {
    func standingBotExecution(
        _ bot: BotDefinition, choice: ProviderTurnChoice, progress: TurnEventSink?, run: String, answerID: String, deliverySurface: String,
        execution: ChatTurnExecution, schemas: [LLMToolSchema], offeredTools: Set<String>, codec: ToolCallCodec, providerNames: ProviderToolNameMap,
        windowTokens: Int, context: TurnContext, seed: ConversationPrefixSeeding.Seed,
        system: String, dispatcher: any ToolDispatchClient, cancelFlagPath: URL,
        turn: Turn, call: LLMCall, work: ChatTurnWork
    ) async -> BotTurnReply {
        func publish(_ text: String) async {
            self.liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run, answer: answerID, .delta(text))
            await progress?(.delta(text))
        }
        var call = call
        let attempts = ConversationWire()
        call[ConversationWire.self] = attempts
        var messages = seed.messages
        var previousContext = context, previousSeed = seed
        var output = ""
        var round = ModelRoundKernel.Stream()
        var outcome = BotTurnReply(reply: "", model: choice.model)
        var correctedDraft = false
        let marker = codec == .textMarkers ? TextMarkerCodec(schemas: schemas, turnActiveTools: offeredTools, turn: turn) : nil
        let reports = work.botOptions.reportSessionID == bot.sessionID
        var corrections = BotCorrections(reports: reports, report: BotJobReport(
            judges: work.botOptions.conditionSessionID == bot.sessionID, compares: !work.botOptions.lastObservation.isEmpty))
        let document = context.settledMessage.flatMap { short in
            seed.sentContext.userText.map { SettledDocuments.Document(runID: run, whole: $0, short: short) }
        }
        do {
            while true {
                try Task.checkCancellation()
                let fitted = try await fitBotRequest(bot, messages: &messages, previousContext: &previousContext,
                    previousSeed: &previousSeed, attempts: attempts, execution: execution, codec: codec, schemas: schemas,
                    providerNames: providerNames, windowTokens: windowTokens, warm: round.warm, system: system, turn: turn, call: call)
                let hold = previousContext.historyReplaySpec?.hold
                let sent: @Sendable () -> Void = { hold?.sent(sessionID: bot.sessionID, surface: "bot", turn: turn) }
                round = ModelRoundKernel.Stream()
                var calls: [LLMStreamToolCall] = []
                var boundary: LLMToolBoundaryReason?
                var separator = output.isEmpty ? "" : "\n\n"
                do {
                    try await ModelRoundKernel.streamRound(llm: llm, messages: fitted.wire, system: system,
                        model: choice.model, schemas: providerNames.schemas, call: call.with(\.currentUserIndex, previousSeed.currentUserIndex)
                            .with(\.sealedMessageCount, SessionHistoryMessages.sealedCount(previousSeed.context))
                            .with(\.measured, (fitted.size.requestCharacters, fitted.size.pictureTokens))
                            .with(\.lifetime.dispatched, sent),
                        codec: codec, round: round, stop: nil) { event, safe in
                        if let document { turn[SettledDocuments.self]?.deliver(document) }
                        switch event {
                        case .textDelta:
                            if !reports, !safe.isEmpty {
                                await publish(separator + safe)
                                separator = ""
                            }
                        case .toolCall(let call): calls.append(call)
                        case .toolBoundary(let reason): boundary = boundary ?? reason
                        case .reasoningRefused: messages = messages.map(\.withoutReasoning)
                        case .keepAlive, .callInput, .replyTextSettled, .reasoning: break
                        }
                    }
                } catch let draft as ModelRoundKernel.DraftLimit {
                    try Task.checkCancellation()
                    guard !correctedDraft, !corrections.correctingReport else { throw draft }
                    correctedDraft = true
                    let kept = reports ? "" : round.visiblePartial(codec)
                    if !kept.isEmpty { output += (output.isEmpty ? "" : "\n\n") + kept }
                    TurnObservation.apply(.draftLimit(bytes: draft.received), kept: kept, to: &messages, surface: "bot", turn: turn)
                    continue
                } catch where call.providerRecovery?.asksAgain == true {
                    try Task.checkCancellation()
                    let kept = reports ? "" : round.visiblePartial(codec)
                    if !kept.isEmpty { output += (output.isEmpty ? "" : "\n\n") + kept }
                    TurnObservation.apply(.boundary(.interrupted), kept: kept, to: &messages, surface: "bot", turn: turn)
                    continue
                }
                let prose = round.visiblePartial(codec)
                let tail = round.visibleTail(codec)
                if !reports, !tail.isEmpty { await publish(separator + tail) }
                let markup = boundary == nil && calls.isEmpty
                    ? try codec.nativeMarkupCalls(in: round.iterAccumulated, schemas: schemas, turn: turn) : nil
                let violation = try boundary == nil
                    ? markup?.violation ?? marker?.malformedCall(in: round.iterAccumulated, resolvesTextCall: { _ in false }) : nil
                let decoded = try boundary == nil && violation == nil ? decodeBotCalls(round.iterAccumulated, calls,
                    markupCalls: markup?.calls, codec: codec, schemas: schemas, turn: turn, providerNames: providerNames) : []
                let decision = corrections.read(prose, violation: violation, hasCalls: !decoded.isEmpty,
                    complete: boundary == nil, output: &output, outcome: &outcome, messages: &messages, turn: turn)
                if decision == .correct { continue }
                if decision == .stop { break }
                let roundText = markup == nil ? round.iterAccumulated : prose
                let thoughts = markup == nil ? round.spokenThoughts : round.spokenThoughts.opening
                round.iterAccumulated = ""
                if let boundary {
                    outcome.status = .failed
                    outcome.detail = "The reply is incomplete (\(boundary.rawValue)); no calls from this round were dispatched."
                    break
                }
                if decoded.isEmpty { break }
                if !reports, !prose.isEmpty {
                    let event = TurnStreamEvent.proseKept(output)
                    liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run, answer: answerID, .progress(event))
                    await progress?(event)
                }
                let prepared = decoded.map { ParsedToolCall(id: $0.id,
                    name: providerNames.providerName(forInternalName: $0.name) ?? $0.name, input: $0.input) }
                let assistant = try ToolCallCodec.assistantMessage(prose: roundText, calls: prepared,
                    pairedIDs: decoded.map(\.id), markerCodec: marker, thoughts: thoughts)
                let imageRound = fitted.pictures.round(turn: turn, window: windowTokens, size: fitted.size)
                imageRound.include(assistant)
                var active = turn
                let carries = HeldSends.Carries(turn: &active)
                defer { carries.finish() }
                active.replyChoices?.wrote(output)
                let batch = try await dispatchBotBatch(decoded, bot: bot, run: run, imageRound: imageRound,
                    providerNames: providerNames, dispatcher: dispatcher, execution: execution, progress: progress,
                    turn: active, work: work, cancelFlagPath: cancelFlagPath, outcome: &outcome)
                if outcome.status != .completed { break }
                if !reports, let closing = TurnEngine.closingWords(batch.results) {
                    let delta = output.isEmpty ? closing : "\n\n" + closing
                    output += delta
                    await publish(delta)
                    break
                }
                messages += [assistant, LLMMessage(role: .user, content: batch.blocks + batch.images)]
            }
        } catch {
            let spent = error as? TurnTokenBudget.Spent
            let stopped = Task.isCancelled || error is CancellationError || spent != nil
            outcome.status = !stopped ? .failed : ChatCancelFlag.interruptedForRestart(cancelFlagPath) ? .interrupted : .stopped
            outcome.detail = spent?.errorDescription ?? (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            if !reports { output += round.visiblePartial(codec) }
        }
        if reports, outcome.status == .failed, let partial = corrections.report.reply { output = partial }
        outcome.reply = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if reports, outcome.status == .completed, !output.isEmpty { await publish(output) }
        outcome.model = choice.model
        return outcome
    }

    private struct BotCorrections {
        enum Decision { case correct, stop, accept }

        let reports: Bool
        var report: BotJobReport
        var correctingReport = false
        var correctedCall = false

        mutating func read(_ prose: String, violation: ToolCallProtocolViolation?, hasCalls: Bool, complete: Bool,
                           output: inout String, outcome: inout BotTurnReply, messages: inout [LLMMessage], turn: Turn) -> Decision {
            if let violation {
                if !reports, !prose.isEmpty {
                    if !output.isEmpty { output += "\n\n" }
                    output += prose
                }
                if correctedCall || correctingReport {
                    outcome.status = .failed
                    outcome.detail = "The helper returned malformed tool-call text during a correction. No further action ran."
                    return .stop
                }
                correctedCall = true
                TurnObservation.apply(.malformedCall(why: violation.modelFeedback), kept: reports ? "" : prose,
                                      to: &messages, surface: "bot", turn: turn)
                return .correct
            }
            correctedCall = false
            if correctingReport, hasCalls {
                outcome.status = .failed
                outcome.detail = "The helper requested an action while correcting its report. No further action ran."
                return .stop
            }
            if reports, complete, !hasCalls {
                if report.accept(prose), let answer = report.reply {
                    outcome.conditionMet = report.conditionMet
                    outcome.coverageGap = report.coverageGap
                    outcome.change = report.changed
                    output = answer
                } else if !correctingReport {
                    correctingReport = true
                    TurnObservation.apply(.helperReport(fields: report.request), kept: prose, to: &messages, surface: "bot", turn: turn)
                    return .correct
                } else {
                    outcome.status = .failed
                    outcome.detail = "The helper's report was incomplete after one correction. Still missing " + report.missing + "."
                }
            } else if !reports {
                if !output.isEmpty && !prose.isEmpty { output += "\n\n" }
                output += prose
            }
            return .accept
        }
    }

    private func fitBotRequest(_ bot: BotDefinition, messages: inout [LLMMessage], previousContext: inout TurnContext,
                               previousSeed: inout ConversationPrefixSeeding.Seed, attempts: ConversationWire,
                               execution: ChatTurnExecution, codec: ToolCallCodec, schemas: [LLMToolSchema],
                               providerNames: ProviderToolNameMap, windowTokens: Int, warm: SessionRequestFit.Warm?,
                               system: String, turn: Turn, call: LLMCall) async throws
        -> (pictures: TurnPictures, wire: [LLMMessage], size: SessionContextMeasurement) {
        var pictures = TurnPictures(messages, opening: previousContext.imageBlocks)
        pictures.bound()
        pictures.settle(into: &messages, seed: &previousSeed, wire: attempts, surface: "bot", sessionID: bot.sessionID, turn: turn)
        previousContext.imageBlocks = previousSeed.context.imageBlocks
        let records = execution.toolRecords
        let additional = try ConversationPrefixSeeding.additionalMessages(in: messages, after: previousSeed)
        let heldWindow = previousContext.historyContextWindow
        let held = try await fitRound(previousContext, codec: codec, round: .init(additional: additional, records: records, warm: warm) {
            try codec.providerMessages($0, records: records)
        }, window: windowTokens, sessionId: bot.sessionID, surface: "bot", turn: turn)
        previousContext = held.context
        previousSeed = held.request.seed
        if previousContext.historyContextWindow != heldWindow {
            call.prefixMeasurement?.set(ConversationPrefixSeeding.telemetry(previousSeed,
                toolSchemaFingerprint: TurnEngine.toolSchemaFingerprint(schemas)))
        }
        let tools = codec.requestTools(providerNames.schemas)
        let fitted = try await ModelRoundKernel.fitAndMeasure(
            TurnPictures(held.conversation, opening: previousContext.imageBlocks), prepared: held, codec: codec, records: records,
            context: previousContext, system: system, tools: tools, window: windowTokens, root: dataRoot,
            surface: "bot", session: bot.sessionID, owner: bot.sessionID, turn: turn, call: call)
        fitted.pictures.settle(into: &messages, seed: &previousSeed, wire: attempts, surface: "bot", sessionID: bot.sessionID, turn: turn)
        previousContext.imageBlocks = previousSeed.context.imageBlocks
        return fitted
    }

    private func decodeBotCalls(_ text: String, _ streamed: [LLMStreamToolCall], markupCalls: [ParsedToolCall]?,
                                codec: ToolCallCodec, schemas: [LLMToolSchema], turn: Turn,
                                providerNames: ProviderToolNameMap) throws -> [ParsedToolCall] {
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

    private func dispatchBotBatch(_ decoded: [ParsedToolCall], bot: BotDefinition, run: String, imageRound: LocalToolImage.Round,
                                  providerNames: ProviderToolNameMap, dispatcher: any ToolDispatchClient, execution: ChatTurnExecution,
                                  progress: TurnEventSink?, turn active: Turn, work: ChatTurnWork, cancelFlagPath: URL,
                                  outcome: inout BotTurnReply) async throws
        -> (blocks: [LLMContentBlock], images: [LLMContentBlock], results: [JSONValue?]) {
        var blocks: [LLMContentBlock] = []
        var images: [LLMContentBlock] = [], results: [JSONValue?] = []
        for call in decoded {
            try Task.checkCancellation()
            let (record, block, pixels) = try await dispatchStandingBotCall(call, bot: bot, run: run, imageRound: imageRound,
                providerNames: providerNames, dispatcher: dispatcher, execution: execution, progress: progress,
                turn: active, work: work)
            let result = record.result
            if call.input["actions"] == nil, case .toolResult(_, let body, _) = block { imageRound.include(textBytes: body.utf8.count) }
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
            results.append(result)
        }
        return (blocks, images, results)
    }
}
