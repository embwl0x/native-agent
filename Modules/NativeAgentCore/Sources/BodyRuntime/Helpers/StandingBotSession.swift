import NativeAgentShared
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import SenseCore
import DeskCore
// Blueprint: | `StandingBotSession.swift` | Helper admission, instructions, replay, tool receipts and reply settlement; a scheduled run's last good observation rides as private working memory, never saved |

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
            try await Self.turnAttachmentInput(message: message, attachments: attachments, dataRoot: dataRoot, runId: run)
        }
        let execution = ChatTurnExecution(mechanicalRow: .botReceipt)
        let choices = ReplyChoices()
        let turn = turn.with(\.execution, execution).with(\.replyChoices, choices).with(\.run, run)
            .with(\.session, bot.sessionID).with(\.userText, message).with(\.fileAccess, fileAccess)
        let envelope = turn.envelope
        let deliverySurface = turn.replyRoute?.surface ?? "bot"
        let taint = turn.peerSteering
        let dispatcher = await makeTracedGatedDispatcher(fileAccess: fileAccess, verifiedSessionId: bot.sessionID, work: work)
        let offeredTools = ToolDispatcher.alwaysOnCoreNames
        let schemas = try await dispatcher.listAvailableToolSchemas(named: offeredTools, turn: turn, surface: "bot")
        let codec = try ToolCallCodec.forProvider(choice.provider)
        let providerNames = ProviderToolNameMap(schemas)
        let replacing = turn.rows.replacementAssistantMessageID != nil
            || turn.rows.replacementUserMessageID != nil
        if !replacing {
            _ = try await appendMessage(sessionId: bot.sessionID, role: "user", content: message,
                runId: run, attachments: attachments, source: "bot", mechanicalRow: .botReceipt,
                messageId: turn.rows.pinnedUserMessageID ?? UUID().uuidString, turn: turn)
        }
        let (context, windowTokens, replacingUserID) = try await standingBotContext(bot, choice: choice, turn: turn,
            run: run, replacing: replacing, input: input, schemas: schemas, codec: codec, privateMemory: work.botOptions.lastObservation)
        let request = try ConversationPrefixSeeding.request(context, codec: codec)
        let seed = request.seed
        let layout = (system: request.system ?? "", segments: request.segments)
        let requestPlan = try request.plan(runID: run, userMessageID: replacingUserID).encoded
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
        modelCall.requestPlan = requestPlan
        modelCall.conversationRequest = true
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
                    return await self.standingBotExecution(bot, choice: choice, progress: progress, run: run,
                        deliverySurface: deliverySurface, execution: execution, schemas: schemas, offeredTools: offeredTools, codec: codec,
                        providerNames: providerNames, windowTokens: windowTokens, context: context, seed: seed, system: layout.system,
                        dispatcher: dispatcher, cancelFlagPath: flag,
                        turn: active, call: call.with(\.turn, active), work: work)
                }
            }
        }
        return try await persistStandingBotReply(reply, bot: bot, choice: choice, progress: progress, turn: turn,
            flag: flag, execution: execution, choices: choices, envelope: envelope, taint: taint, run: run,
            turnID: turnID, answerID: answerID, deliverySurface: deliverySurface, started: started)
        }
    }

    private func standingBotContext(
        _ bot: BotDefinition, choice: ProviderTurnChoice, turn: Turn, run: String, replacing: Bool,
        input: TurnAttachmentInput, schemas: [LLMToolSchema], codec: ToolCallCodec, privateMemory: String
    ) async throws -> (context: TurnContext, windowTokens: Int, replacingUserID: String?) {
        let historyRead = history.promptMessagesWithStats(
            transcript: try await history.transcriptBytes(forSessionId: bot.sessionID).bytes
        )
        var rows = try historyRead.checkedMessages()
        var replacingUserID = turn.rows.replacementUserMessageID
        if replacing, let asked = rows.lastIndex(where: { $0.role == "user" }) {
            guard case .object(let row)? = rows[asked].extras, case .string(let id)? = row["id"] else {
                throw ProviderRoutingError.configurationFailed("The helper's saved question has no readable identity.")
            }
            replacingUserID = id
        }
        let asking = rows.last { row in
            row.extras?.objectValue.map { SentTurnContext.matches($0, runID: run, userMessageID: replacingUserID) } ?? false
        }
        let currentUser = await SessionHistoryPromptRenderer.renderables(asking.map { [$0] } ?? [], dataRoot: dataRoot,
            cacheableOnly: false).first
        rows = SessionHistoryTail.select(rows,
            beforeQuestionID: replacing ? replacingUserID : nil, excludingRunID: replacing ? nil : run)
        let historyBudget = try ContextBudgetPolicy.resolve(turn: turn, dataRoot: dataRoot)
        guard let windowTokens = historyBudget.windowTokens else {
            throw ProviderRoutingError.configurationFailed("The helper model's default window is unavailable.")
        }
        var messages: [LLMMessage] = []
        var historyRowCharacters: [String: Int] = [:]
        var historySnapshot: SessionHistoryTail?
        var contextWindow = "0:"
        if let admitted = await SessionHistoryMessages.admission(
            messages: rows, dataRoot: dataRoot, historyLimit: historyLimit, budget: historyBudget) {
            let projected = SessionHistoryMessages.project(admitted)
            messages = projected.messages
            historyRowCharacters = projected.rowCharacters
            historySnapshot = SessionHistoryTail(admitted, rowCharacters: projected.rowCharacters)
            contextWindow = projected.contextWindow
        }
        let system = try BotChatContract.instructions(for: bot)
        guard let budget = turn.tokenBudget else { throw BotRunnerError.cannotRun("The helper's token allowance is unavailable.") }
        let runInstructions = try BotChatContract.runInstructions(budget)
        var contactThread = ""
        let agentName = PersonaCompiler.agentDisplayName(dataRoot: dataRoot)
        let thread = try ContactThread.lines(dataRoot: dataRoot, owner: bot.sessionID, tailBytes: 96_000)
        do {
            let said = thread.suffix(30).compactMap { line -> String? in
                let words = line.text.components(separatedBy: "\n").drop { $0.hasPrefix("[") }
                    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return nil }
                return (line.role == "assistant" ? agentName : "You") + ": " + String(words.prefix(800))
            }
            if !said.isEmpty {
                contactThread = "What has passed between you and \(agentName) so far, oldest first. \(agentName) sees only what you send"
                    + " with agent.message; this run's own reply goes to whoever ran you, not to \(agentName):\n" + said.joined(separator: "\n\n")
            }
        }
        var context = TurnContext(surface: "bot", personaDocs: [:], personaFingerprint: "", recalled: [],
            modelId: choice.model, reasoningEffort: choice.reasoningEffort, providerId: choice.provider,
            toolsAvailable: schemas.map(\.name), userMessage: input.userMessage, toolSchemas: schemas,
            imageBlocks: input.imageBlocks, historyMessages: messages,
            turnReach: TurnReach())
            .composing(SystemPromptSegments(stable: system, dynamic: [runInstructions, contactThread].filter { !$0.isEmpty }.joined(separator: "\n\n")),
                tools: nil)
        context.historyContextWindow = contextWindow
        context.privateWorkingMemory = privateMemory
        context.historyRowCharacters = historyRowCharacters
        context.historyReplaySpec = SessionReplaySpec(historyLimit: historyLimit,
            excludedRunID: replacing ? nil : run,
            replacementUserMessageID: replacing ? replacingUserID : nil)
        context.historyReplaySpec?.historySnapshot = historySnapshot
        context.historyReplaySpec?.currentUser = currentUser
        context = try await fitSessionRequest(context, codec: codec, window: windowTokens, sessionId: bot.sessionID,
            surface: "bot", turn: turn)
        return (context, windowTokens, replacingUserID)
    }

    func dispatchStandingBotCall(_ call: ParsedToolCall, bot: BotDefinition, run: String, imageRound: LocalToolImage.Round,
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
        let sink = LocalToolImage.pixelCapableTools.contains(ToolNameAliases.canonical(call.name)) ? LocalToolImage.Sink(round: imageRound) : nil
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
        await progress?(.toolResult(id: invocationID, name: call.name, output: record.result))
        let images = sink?.finish(success: ok && !Task.isCancelled, keeping: execution.keepReplyImages) ?? []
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
        let attachments = ChatGeneratedImageArtifacts.attachments(from: execution.toolRecords, chosen: choices.paths(for: turn), dataRoot: dataRoot)
        reply.artifacts = attachments.map {
            var artifact = BotArtifact(name: $0.name ?? "Artifact", path: $0.path ?? "")
            artifact.type = $0.type; artifact.mime = $0.mime; artifact.byteSize = $0.byteSize
            return artifact
        }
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
                    self.liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run,
                        .incomplete(outcome.reply, status: outcome.status.rawValue), savedPartial: outcome.reply)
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
                self.liveTurns?.emit(sessionId: bot.sessionID, surface: deliverySurface, runId: run,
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
