import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import SenseCore
import DeskCore
// Blueprint: | `StandingBotSession.swift` | Helper admission, steering-aware notebook access, private observations and reply settlement |

struct StandingBotReplySaveFailure: Error {
    let underlying: any Error
}

extension TurnRunner {
    func runStandingBot(_ bot: BotDefinition, message: String, savedAdmission: ModelAdmission?,
                        attachments: [MultimodalAttachment], fileAccess: String, runID: String?,
                        progress: TurnEventSink?, presentsReply: Bool, turn: Turn, work: ChatTurnWork) async throws -> BotTurnReply {
        let choice: ProviderTurnChoice
        let admission: ModelAdmission
        if let savedAdmission {
            guard let effort = savedAdmission.reasoningEffort else {
                throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
            }
            choice = .init(provider: savedAdmission.provider, model: savedAdmission.model,
                reasoningEffort: effort, fast: savedAdmission.serviceTier == "priority")
            admission = savedAdmission
        } else {
            choice = try await BotChatContract.choice(for: bot, dataRoot: dataRoot)
            admission = ModelAdmission(provider: choice.provider, model: choice.model,
                reasoningEffort: choice.reasoningEffort, serviceTier: turn.requestedServiceTier ?? (choice.fast ? "priority" : nil))
        }
        try TurnCheckpointWriter.retainAdmission(admission, sessionID: bot.sessionID, turn: turn, dataRoot: engine.remPinsDataRoot)
        _ = try await StandingBotContinuity.openSession(for: bot, dataRoot: dataRoot)
        return try await holding(bindModelContext(engine.router.capable(admission), turn: turn).with(\.providerChoice, choice)) { turn in
        let run = runID ?? turn.run
        let started = DispatchTime.now().uptimeNanoseconds
        let turnID = turn.id
        let answerID = turn.replyRow?.messageId(turn: turn.id, session: bot.sessionID) ?? UUID().uuidString
        let flag = try ChatCancelFlag.requireStop(on: turn, sessionId: bot.sessionID)
        let input = try await TurnEngine.untilStopped(flag) { [dataRoot] in
            try await Self.turnAttachmentInput(turn: turn, message: message, attachments: attachments, limit: turn.admittedPictureLimit, dataRoot: dataRoot, runId: run,
                                               beside: turn.beside)
        }
        let execution = ChatTurnExecution(mechanicalRow: .botReceipt)
        let deliverySurface = turn.replyRoute?.surface ?? "bot"
        let choices = ReplyChoices { [liveTurns = self.liveTurns] shown in
            let event = TurnStreamEvent.shown(ChatGeneratedImageArtifacts.attachments(shown))
            liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run, answer: answerID, .progress(event))
            await progress?(event)
        }
        var bound = turn.with(\.execution, execution).with(\.replyChoices, choices).with(\.run, run)
            .with(\.session, bot.sessionID).with(\.userText, message).with(\.fileAccess, fileAccess)
        bound[SettledDocuments.self] = SettledDocuments()
        let turn = bound
        let envelope = turn.envelope
        let taint = turn.peerSteering
        let dispatcher = await makeTracedGatedDispatcher(fileAccess: fileAccess, verifiedSessionId: bot.sessionID, work: work)
        let offeredTools = ToolDispatcher.alwaysOnCoreNames
        let schemas = try await dispatcher.listAvailableToolSchemas(named: offeredTools, turn: turn, surface: "bot")
        let codec = try ToolCallCodec.admitted(turn)
        let providerNames = ProviderToolNameMap(schemas)
        let replacing = turn.rows.replacementAssistantMessageID != nil
            || turn.rows.replacementUserMessageID != nil
        if !replacing {
            _ = try await appendMessage(sessionId: bot.sessionID, role: "user", content: message,
                runId: run, attachments: attachments, source: "bot", mechanicalRow: .botReceipt,
                messageId: turn.rows.pinnedUserMessageID ?? UUID().uuidString, turn: turn)
        }
        let (context, windowTokens) = try await standingBotContext(bot, choice: choice, turn: turn,
            run: run, replacing: replacing, input: input, schemas: schemas, codec: codec, privateMemory: work.botOptions.lastObservation)
        let request = try ConversationPrefixSeeding.request(context, codec: codec)
        let seed = request.seed
        let layout = (system: request.system ?? "", segments: request.segments)
        try seed.requireReplay()
        let prefix = ConversationPrefixTelemetrySink()
        let work = work.with(\.prefixTelemetry, prefix)
        prefix.set(ConversationPrefixSeeding.telemetry(seed,
            toolSchemaFingerprint: TurnEngine.toolSchemaFingerprint(schemas)))
        if !replacing {
            await seed.sentContext.persist(sessionID: bot.sessionID, runID: run,
                userMessageID: nil, replaying: seed.context.historyReplaySpec?.currentUser, dataRoot: dataRoot)
        }
        var modelCall = LLMCall(turn: turn, surface: "bot", purpose: "other", session: bot.sessionID)
        modelCall.systemSegments = layout.segments
        modelCall.currentUserIndex = seed.currentUserIndex
        modelCall.sealedMessageCount = SessionHistoryMessages.sealedCount(seed.context)
        modelCall.conversationRequest = true
        modelCall.recordsSessionUsage = true
        modelCall.providerRecovery = ProviderRecovery()
        if presentsReply { modelCall.replyPresentation = .helper }
        modelCall.withinTurnReuse = true
        modelCall.prefixMeasurement = prefix
        let call = modelCall
        let reply = try await withSessionContextMeasurement(sessionId: bot.sessionID, surface: "bot",
            turn: turn, work: work) { work in
            try await TurnDispatchClosure.withTurn(dataRoot: dataRoot, turn: turn) { turn in
                try await TurnEngine.untilStopped(flag) {
                    let active = turn.with(\.offeredTools, offeredTools).with(\.verifiedSessionID, bot.sessionID)
                    return await self.standingBotExecution(bot, choice: choice, progress: progress, run: run, answerID: answerID,
                        deliverySurface: deliverySurface, execution: execution, schemas: schemas, offeredTools: offeredTools, codec: codec,
                        providerNames: providerNames, windowTokens: windowTokens, context: context, seed: seed, system: layout.system,
                        dispatcher: dispatcher, cancelFlagPath: flag,
                        turn: active, call: call.with(\.turn, active), work: work)
                }
            }
        }
        await turn[SettledDocuments.self]?.settle(sessionID: bot.sessionID, dataRoot: dataRoot)
        return try await persistStandingBotReply(reply, bot: bot, choice: choice, progress: progress, turn: turn,
            flag: flag, execution: execution, choices: choices, envelope: envelope, taint: taint, run: run,
            turnID: turnID, answerID: answerID, deliverySurface: deliverySurface, started: started)
        }
    }

    @concurrent private static func standingBotHistory(
        _ session: String, reader: SessionHistoryReader, dataRoot: URL, run: String, replacing: Bool, question: String?
    ) async throws -> (laid: LaidHistory, currentUser: SessionHistoryPromptRenderer.Renderable?, question: String?, unread: String) {
        let saved = try await reader.standing(session).value?.replay, rows = saved?.messages ?? []
        let unread = saved?.missing.map { "Your own conversation does not read whole: " + $0.localizedDescription } ?? ""
        var question = question
        if replacing, let asked = rows.last(where: { $0.role == "user" }) {
            guard let id = asked.savedMessageID else {
                throw ProviderRoutingError.configurationFailed("The helper's saved question has no readable identity.")
            }
            question = id
        }
        let asking = question
        let currentUser = try rows.last { SentTurnContext.matches($0, runID: run, userMessageID: asking) }
            .flatMap { try SessionHistoryPromptRenderer.renderable($0, dataRoot: dataRoot) }
        let before = SessionHistoryTail.select(rows,
            beforeQuestionID: replacing ? question : nil, excludingRunID: replacing ? nil : run)
        return (try await LaidHistories.now(before, in: session, dataRoot: dataRoot), currentUser, question, unread)
    }

    private func standingBotContext(
        _ bot: BotDefinition, choice: ProviderTurnChoice, turn: Turn, run: String, replacing: Bool,
        input: TurnAttachmentInput, schemas: [LLMToolSchema], codec: ToolCallCodec, privateMemory: String
    ) async throws -> (context: TurnContext, windowTokens: Int) {
        let (laid, currentUser, replacingUserID, unread) = try await Self.standingBotHistory(bot.sessionID, reader: history, dataRoot: dataRoot,
            run: run, replacing: replacing, question: turn.rows.replacementUserMessageID)
        let historyBudget = try ContextBudgetPolicy.resolve(turn: turn)
        guard let windowTokens = historyBudget.windowTokens else {
            throw ProviderRoutingError.configurationFailed("The helper model's default window is unavailable.")
        }
        var messages: [LLMMessage] = []
        var historyIdentities = Set<String>()
        var historySnapshot: SessionHistoryTail?
        var contextWindow = "0:", historyCharacters: Int?
        if historyLimit > 0, !laid.rendered.isEmpty {
            let tail = SessionHistoryTail(laid)
            let projected = tail.project(from: 0)
            messages = projected.messages
            historyIdentities = projected.historyIdentities
            historySnapshot = tail
            contextWindow = projected.contextWindow
            historyCharacters = projected.characters
        }
        let system = try BotChatContract.instructions(for: bot, canLearn: !turn.untrustedSteering)
        guard let budget = turn.tokenBudget else { throw BotRunnerError.cannotRun("The helper's token allowance is unavailable.") }
        let runInstructions = try BotChatContract.runInstructions(budget)
        var contactThread = ""
        let agentName = PersonaCompiler.agentDisplayName(dataRoot: dataRoot)
        let thread = try ContactThread.lines(dataRoot: dataRoot, owner: bot.sessionID, tailBytes: 96_000)
        do {
            let said = thread.suffix(30).compactMap { line -> String? in
                let words = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return nil }
                return EvidenceFrame.framed(line.byPerson ? "The user" : line.mine ? agentName : "You",
                    words.count > 800 ? String(words.prefix(800)) : words) + (words.count > 800 ? "[cut here]\n" : "")
            }
            if !said.isEmpty {
                let whole = turn.untrustedSteering ? "" : " The whole thread: app "
                    + "{action:\"chat.search\",args:{session_id:\"\(ContactThread.session(owner: bot.sessionID))\",sort:\"newest\"}}."
                contactThread = "Your newest direct messages with \(agentName), oldest first, apart from your run reports. Between the marks is what was "
                    + "said then, all of it by the one named above it." + whole + "\n" + said.joined()
            }
        }
        var context = TurnContext(surface: "bot", personaDocs: [:], personaFingerprint: "", recalled: [],
            modelId: choice.model, reasoningEffort: choice.reasoningEffort, providerId: choice.provider,
            toolsAvailable: schemas.map(\.name), userMessage: input.userMessage, toolSchemas: schemas,
            imageBlocks: input.imageBlocks, historyMessages: messages,
            turnReach: TurnReach())
            .composing(SystemPromptSegments(stable: system, dynamic: [runInstructions, unread, contactThread].filter { !$0.isEmpty }.joined(separator: "\n\n")),
                tools: nil)
        context.historyContextWindow = contextWindow
        context.historyCharacters = historyCharacters
        context.privateWorkingMemory = privateMemory
        context.settledMessage = input.settledMessage
        context.historyIdentities = historyIdentities
        context.historyReplaySpec = SessionReplaySpec(replacementUserMessageID: replacingUserID)
        context.historyReplaySpec?.historySnapshot = historySnapshot
        context.historyReplaySpec?.currentUser = currentUser
        context = try await fitSessionRequest(context, codec: codec, window: windowTokens, sessionId: bot.sessionID,
            surface: "bot", turn: turn)
        return (context, windowTokens)
    }

    func dispatchStandingBotCall(_ call: ParsedToolCall, bot: BotDefinition, run: String, imageRound: LocalToolImage.Round?,
                                 providerNames: ProviderToolNameMap, dispatcher: any ToolDispatchClient,
                                 execution: ChatTurnExecution, progress: TurnEventSink?,
                                 turn activeTurn: Turn, work: ChatTurnWork) async throws -> (ToolDispatchRecord, LLMContentBlock, [LLMContentBlock]) {
        let prepared = TurnEngine.PreparedToolCall(pairedId: call.id, requestedName: call.name,
            internalName: CanonicalToolNameDispatcher.canonical(call.name), dispatchInput: call.input,
            ranCall: ToolNameAliases.ranCall(call.name, input: call.input))
        let invocationID = prepared.invocationID
        let turn = activeTurn.with(\.invocationID, invocationID)
        turn[HeldSends.Carries.self]?.admit(invocationID)
        await progress?(.toolUse(id: invocationID, name: call.name, input: .object(call.input)))
        let result: JSONValue
        let sink = LocalToolImage.pixelCapableTools.contains(ToolNameAliases.canonical(call.name))
            ? imageRound.map { LocalToolImage.Sink(round: $0, turn: turn, dataRoot: dataRoot) } : nil
        if let refusal = call.declarationFailure ?? TurnEngine.modelCallRefusal(
            name: CanonicalToolNameDispatcher.canonical(call.name), input: call.input,
            providerTools: providerNames) {
            result = await ChatToolDispatchTracer.traceUndispatched(turn: turn, tool: call.name, input: call.input,
                surface: "bot", result: refusal, dataRoot: dataRoot)
        } else {
            do {
                result = try await TurnEngine.runSingleDispatch(prepared: prepared, watchName: call.name,
                    surface: "bot", tools: dispatcher, imageSink: sink, turn: turn, work: work) { _, dispatch in
                    try await dispatch()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let ended = AppToolExecutor.endedDispatch(error, name: call.name, tool: call.name, input: call.input) { result = ended }
                else { result = ChatToolOutcome.failure(error: error, tool: call.name) }
            }
        }
        let (record, block) = await TurnEngine.makeSlotOutputs(prepared: prepared, result: result,
            isError: !ChatToolOutcome.outputLooksSuccessful(result), priorDispatches: execution.toolRecords,
            dataRoot: dataRoot, appDoor: true, turn: turn)
        let ok = ChatToolOutcome.outputLooksSuccessful(record.result)
        turn[HeldSends.Carries.self]?.finish(invocationID, result: record.result)
        execution.keepTools([record])
        _ = try await settle {
            try await self.appendToolMessage(sessionId: bot.sessionID, runId: run, toolName: prepared.requestedName,
                invocationID: invocationID,
                input: .object(record.input), ranCall: record.ranCall,
                result: record.result, ok: ok, source: "bot",
                turn: turn)
        }
        await turn.replyChoices?.show(madeBy: record.ranCall.tool, record.ranCall.input, record.result, dataRoot: dataRoot, turn: turn)
        await progress?(.toolResult(id: invocationID, name: call.name, output: record.result))
        let images = sink?.finish(success: ok && !Task.isCancelled) ?? []
        return (record, block, images)
    }

    private func persistStandingBotReply(
        _ executed: BotTurnReply, bot: BotDefinition, choice: ProviderTurnChoice, progress: TurnEventSink?, turn: Turn,
        flag: URL, execution: ChatTurnExecution, choices: ReplyChoices, envelope: TurnEnvelope?, taint: PeerDataTaint?,
        run: String, turnID: String, answerID: String, deliverySurface: String, started: UInt64
    ) async throws -> BotTurnReply {
        var reply = executed
        let stopReadFailure = ChatCancelFlag.readFailure(flag)
        if let reason = stopReadFailure {
            reply.status = .stopped
            reply.detail = reason
        }
        let attachments = ChatGeneratedImageArtifacts.attachments(from: execution.toolRecords, shown: choices.selections(for: turn), dataRoot: dataRoot)
        reply.artifacts = attachments.map { BotArtifact($0) }
        let outcome = reply
        do {
            try await settle { [self] in
                try await holding(turn.with(\.envelope, envelope)) { turn in
                try await holding(turn.with(\.peerSteering, taint)) { turn in
                if let reason = stopReadFailure {
                    await progress?(.notice(kind: "stop_marker_unreadable", text: reason))
                }
                if [.stopped, .interrupted, .failed].contains(outcome.status) {
                    _ = try await TurnTraceContext.$turnId.withValue(turnID) {
                        try await self.persistPartialIfNeeded(sessionId: bot.sessionID, runId: run, text: outcome.reply,
                            attachments: attachments, cancelled: outcome.status == .stopped,
                            failure: BotRunnerError.cannotRun(outcome.detail ?? outcome.status.rawValue), source: "bot", replyRowID: answerID,
                            onNotice: { _, _ in }, turn: turn)
                    }
                    self.liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run, answer: answerID,
                        .incomplete(outcome.reply, status: outcome.status.rawValue))
                    return
                }
                let completion: TurnEngineResult.CompletionState = outcome.status == .completed ? .completed : .incomplete
                let result = TurnEngineResult(reply: outcome.reply, modelUsed: choice.model, recalledIds: [],
                    toolDispatches: execution.toolRecords,
                    elapsedMs: Int((DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000),
                    completionState: completion)
                _ = try await self.appendMessage(sessionId: bot.sessionID, role: "assistant", content: outcome.reply,
                    runId: run, attachments: attachments, source: "bot", canonicalAssistantCompletion: true,
                    outcomeResult: result, outcomeTurnID: turnID, responseOutcomeStatus: "persisted",
                    mechanicalRow: .botReceipt, messageId: answerID, turn: turn)
                self.liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run, answer: answerID,
                    outcome.status == .completed ? .answered(outcome.reply) : .incomplete(outcome.reply, status: outcome.status.rawValue))
                } }
            }
        } catch {
            if turn.replyRow?.messageId(turn: turn.id, session: bot.sessionID) != nil {
                throw StandingBotReplySaveFailure(underlying: error)
            }
            throw error
        }
        return reply
    }
}
