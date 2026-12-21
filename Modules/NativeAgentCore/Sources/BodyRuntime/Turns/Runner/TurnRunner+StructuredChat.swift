import Dispatch
import Foundation
import Synchronization
import SenseCore
import DeskCore
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import MacNerves
import NativeAgentShared
// Blueprint: | `TurnRunner+StructuredChat.swift` | Execute and settle structured chat with current helper notebook access |

extension TurnRunner {
    func executeStructuredChatStreaming(
        message: String,
        sessionId resolvedSession: String,
        model: String,
        reasoningEffort: String,
        fileAccess: String,
        attachments: [MultimodalAttachment],
        persona: String?,
        surface: String,
        suppressUserAppend: Bool,
        progress: TurnEventSink?,
        turn: Turn, work: ChatTurnWork, checkpointWrite: Result<Void, any Error>
    ) async throws -> StructuredChatExecution {
        let persona = PersonaSelection.current() ?? persona
        let requestedFileAccess = fileAccess
        let fileAccess = DoorPipeline.sharedFileAccess(requestedFileAccess)
        return try await holding(work.with(\.senseReads, SenseTurnReads())) { work in
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && attachments.isEmpty {
            throw ChatOrchestrationError.emptyMessage
        }

        let runId = turn.run
        let boundTurnId = turn.id
        var acceptedTurn = turn.with(\.session, resolvedSession)
        acceptedTurn.fileAccess = requestedFileAccess
        acceptedTurn.fileAccess = fileAccess
        if !suppressUserAppend { acceptedTurn.rows.hiddenInput = nil }
        acceptedTurn.rows.hiddenInput?.persona = persona
        let turn = acceptedTurn
        let cancelFlagPath = try ChatCancelFlag.requireStop(on: turn, sessionId: resolvedSession)
        return try await TurnTraceContext.$turnId.withValue(boundTurnId) {
        return try await SessionTurnDelivery.withDelivery(dataRoot: dataRoot, sessionID: resolvedSession,
            runID: runId, surface: surface, observer: progress, turn: turn, resolver: sessionDelivery) { progress in
        let noticeSink: @Sendable (String, String) async -> Void = { kind, text in
            await progress(.notice(kind: kind, text: text))
        }
        let heardID = suppressUserAppend ? turn.envelope?.answerExperienceID ?? boundTurnId : boundTurnId
        let outputMilestoneGate = TurnLifecycleFirstOutputGate()
        let loopObservation = ToolLoopTraceObservation()
        let replyChoices = ReplyChoices()
        let structured = StructuredTurnCall(message: message, attachments: attachments, persona: persona,
            surface: surface, suppressUserAppend: suppressUserAppend, fileAccess: fileAccess,
            resolvedSession: resolvedSession, runId: runId, boundTurnId: boundTurnId, heardID: heardID,
            cancelFlagPath: cancelFlagPath, outputMilestoneGate: outputMilestoneGate,
            loopObservation: loopObservation, replyChoices: replyChoices, noticeSink: noticeSink, progress: progress)
        let outcome: Result<ProducedChatTurn, any Error>
        do {
        try checkpointWrite.get()
        let admittedAt = clock()
        await ChatTurnSteering.shared.noteTurnActivity(for: dataRoot, at: admittedAt)
        let taint = turn.peerSteering
        var envelope = TurnEnvelope.current(turn: turn, surface: surface)
        envelope.answerExperienceID = heardID
        outcome = .success(try await holding(turn) { turn in
            try await holding(turn.with(\.envelope, envelope)) { turn in
                try await withSessionContextMeasurement(sessionId: resolvedSession, surface: surface,
                    turn: turn, work: work) { work in
                    try await executeStructuredTurn(structured, turn: turn.with(\.peerSteering, taint), work: work)

                }
            }
        })
        } catch {
            if ChatCancelFlag.readFailure(cancelFlagPath) != nil { outcome = .failure(CancellationError()) }
            else if case .streamCancelled = error as? TurnEngineError { outcome = .failure(CancellationError()) }
            else { outcome = .failure(error) }
        }
        let (origin, partialContext, steeringToken) = (structured.origin, structured.partialContext,
            structured.steeringToken)
        var envelope = TurnEnvelope.current(turn: turn, surface: surface)
        envelope.answerExperienceID = heardID
        let settlementTurn = turn.with(\.envelope, envelope)
            .with(\.afterTurnOrigin, origin).with(\.notices, noticeSink)
        let closeSteering = turn.admissionToken == nil
        let replyRowID = turn.replyRow?.messageId(turn: turn.id, session: resolvedSession)
        guard let settlement = structured.settlement.take() else { preconditionFailure("Structured chat already settled") }
        let result = try await settlement.settle { [self, settlementTurn, work, origin, partialContext, steeringToken] in
            try await TurnTraceContext.$bus.withValue(turnTraceBus) {
                await TurnTraceContext.$turnId.withValue(settlementTurn.id) {
                    let saved = await self.settleStructuredChatTurn(
                        outcome, observation: loopObservation, context: partialContext,
                        message: message, sessionId: resolvedSession, runId: runId, turnId: boundTurnId, replyRowID: replyRowID,
                        heardID: heardID, model: model, reasoningEffort: reasoningEffort, persona: persona,
                        surface: surface, suppressUserAppend: suppressUserAppend, chosenPaths: replyChoices.paths(for: settlementTurn),
                        cancelFlagPath: cancelFlagPath,
                        outputMilestoneGate: outputMilestoneGate, noticeSink: noticeSink,
                        turn: settlementTurn, work: work)
                    if closeSteering {
                        await ChatTurnSteering.shared.closeTurn(sessionId: resolvedSession, token: steeringToken)
                    }
                    return saved
                }
            }.get()
        }
        if case .success = result.turn, let suffix = TurnSettle.takeStreamSuffix(turn: turn) {
            await progress(.delta(suffix))
        }
        return result
        }
        }
        }
    }

    private func executeStructuredTurn(_ structured: StructuredTurnCall, turn: Turn,
                                       work: ChatTurnWork) async throws -> ProducedChatTurn {
        var admitted = turn
        let savedRoute = admitted.resumingCheckpoint?.admittedRoute(for: admitted)
        if let savedRoute {
            admitted.admission = try engine.router.requireAdmittedRoute(savedRoute)
        }
        let (attachmentInput, imageBlocks, modelMessage, ask) = try await openStructuredTurn(structured, turn: admitted, work: work)
        if structured.missingUserRow != nil || admitted[HiddenInputWithoutRow.self] != nil {
            admitted[HiddenInputWithoutRow.self] = structured.missingUserRow
        }
        if savedRoute == nil {
            guard let route = admitted.admission else {
                throw ProviderRoutingError.configurationFailed("The turn's admitted provider route is unavailable.")
            }
            admitted.admission = try engine.router.requireAdmittedRoute(route)
        }
        let turn = admitted
        let gated = makeTracedGatedDispatcher(fileAccess: structured.fileAccess, verifiedSessionId: structured.resolvedSession, work: work)
        let (opening, trace) = try await admitContext(structured, imageBlocks: imageBlocks, modelMessage: modelMessage, answer: ask.answer, turn: turn)
        try await MindStream.admitThought(turn)
        let fromUser = Self.isUsersTurn(surface: structured.surface, sessionId: structured.resolvedSession, dataRoot: dataRoot, turn: turn)
        if fromUser { UserTurnStamp.record(dataRoot: dataRoot, key: structured.runId, door: structured.surface) }
        let (message, persona, session) = (structured.message, structured.persona, structured.resolvedSession)
        let context = LazyContextBox(opening: opening) { [self] in
            try await prepareStructuredContext(message: message, persona: persona, session: session, turn: turn, work: work,
                attachmentInput: attachmentInput, opening: opening, trace: trace, fromUser: fromUser)
        }
        if turn.originPrincipal == "person" || fromUser { context.start() }
        do {
            let result = try await runStructuredTurn(structured, turn: turn, work: work, ask: ask, gated: gated, context: context)
            await context.finish()
            return result
        } catch {
            await context.finish()
            structured.partialContext = context.opened?.context
            throw error
        }
    }

    private func openStructuredTurn(
        _ structured: StructuredTurnCall, turn: Turn, work: ChatTurnWork
    ) async throws -> (attachmentInput: TurnAttachmentInput, imageBlocks: [LLMContentBlock], modelMessage: String,
                       ask: TurnAsk) {
        let (message, attachments, persona, surface) = (structured.message, structured.attachments,
            structured.persona, structured.surface)
        let (suppressUserAppend, resolvedSession, runId, boundTurnId) = (structured.suppressUserAppend,
            structured.resolvedSession, structured.runId, structured.boundTurnId)
        let (heardID, noticeSink) = (structured.heardID, structured.noticeSink)
        let attachmentInput = try await TurnEngine.untilStopped(structured.cancelFlagPath) { [dataRoot] in
            try await Self.turnAttachmentInput(message: message, attachments: attachments, dataRoot: dataRoot,
                                               queryUserMessage: turn.queryUserMessage, runId: runId)
        }
        let imageBlocks = attachmentInput.imageBlocks
        var modelMessage = attachmentInput.userMessage
        if let budget = turn.tokenBudget {
            let helperInstructions = try turn.workingHelper.map {
                try BotChatContract.standingInstructions(for: $0, canLearn: botNotebookWritable(turn: turn, surface: surface))
            }
            if let helperInstructions {
                modelMessage = try [helperInstructions, BotChatContract.runInstructions(budget), "Message for this turn:\n" + modelMessage]
                    .joined(separator: "\n\n")
            }
        }

        let transcriptStart = DispatchTime.now().uptimeNanoseconds
        if !suppressUserAppend {
            structured.origin = try await appendArrivalRow(
                message: message, sessionId: resolvedSession, surface: surface,
                runId: runId, attachments: attachments, persona: persona, turn: turn)
            structured.arrivalPath = "appendOrVerify"
        } else {
            let rows = turn.rows
            let consumed = try await consumeEnqueuedMessage(sessionId: resolvedSession, runId: runId,
                hidden: rows.hiddenInput != nil && rows.replacementUserMessageID == nil
                    && rows.replacementAssistantMessageID == nil && rows.questionRunID == nil
                    && rows.pinnedUserMessageID == nil && turn.resumingCheckpoint == nil)
            structured.origin = consumed.origin
            structured.missingUserRow = consumed.missing
            structured.arrivalPath = consumed.cleared ? "queued" : "lookup"
        }
        structured.arrivalUs = Int64(clamping: (DispatchTime.now().uptimeNanoseconds &- transcriptStart) / 1_000)
        let attribution = structured.origin?.attribution ?? turn.messageAttribution
        let speaker = attribution?.heardFrom ?? turn.originPrincipal
        var evidence = (structured.origin.map { [Self.transcriptRef(resolvedSession, $0.messageId)] } ?? [])
            + [.init(source: "door", id: turn.arrivalSurface(authorizing: surface))]
        if speaker == "self", turn.origin?.authored == .agent, turn.origin?.replyTo == nil {
            evidence.append(.init(source: "speaker", id: speaker))
        }
        var heard = Experience(id: heardID, kind: .heard, evidence: evidence,
            addressedTo: ["self"], owes: ["answer": .init(to: "conversation:" + resolvedSession)],
            steeredBy: turn.steeringStamp())
        heard.attribution = attribution
        let correlation = turn.replyRoute?.correlationId
        var heardWrites: [ExperienceStore.Write] = []
        if heardID == boundTurnId {
            heardWrites += [.begin(heard), .append([.face(Self.face(message, attachments, from: speaker))], to: heardID)]
        }
        heardWrites.append(.append([.progress("working"), .evidence(.init(source: "run", id: runId)),
                                    .evidence(.init(source: "runtime", id: ExperienceStore.processID))], to: heardID))
        if let correlation {
            heardWrites.append(.append([.evidence(.init(source: "correlation", id: correlation))], to: heardID))
        }
        ExperienceStore.record(dataRoot, heardID, heardWrites)
        let ask = TurnAsk(heard: heardID, continuing: heardID != boundTurnId, run: runId,
                          answer: heardID == boundTurnId ? heard.owes["answer"] : nil)
        let steeringPersister: ChatTurnSteering.Persister = { [weak self] sid, offer in
            guard let self else { return false }
            let arrival = offer.arrival, enqueueRunID = offer.turn.run
            if arrival.row == .hidden {
                guard MindStream.boundThoughtID(offer.turn) != nil else { return true }
                do {
                    guard let fileAccess = offer.turn.fileAccess else {
                        throw PersistenceCoreError.ioFailure("The thought has no recorded file-access request.")
                    }
                    try await self.retainOpeningCheckpoint(message: arrival.words, session: sid, surface: arrival.surface,
                        fileAccess: DoorPipeline.sharedFileAccess(fileAccess), turn: offer.turn)
                    return true
                } catch {
                    await MindStream.oweThought(MindStream.thoughtID(offer.turn.run), turnID: offer.turn.id, error: error, dataRoot: self.dataRoot)
                    return false
                }
            }
            return await holding(offer.turn) { turn in
            do {
                let steeringOrigin: AfterTurnOrigin?
                if arrival.row == .saved { steeringOrigin = try await self.consumeEnqueuedMessage(sessionId: sid, runId: turn.run).origin }
                else {
                    steeringOrigin = try await self.enqueueSteeringMessage(message: arrival.words, sessionId: sid, surface: arrival.surface,
                        attachments: arrival.attachments, turn: turn)
                }
                await holding(turn.with(\.afterTurnOrigin, steeringOrigin)) { turn in
                    await TurnTraceContext.$bus.withValue(self.turnTraceBus) {
                        await TurnTraceContext.$turnId.withValue(enqueueRunID) {
                            let afterReply = await self.engine.deferMemoryPromotion(
                                userMessage: arrival.words, assistantMessage: "", toolDispatches: [],
                                sessionId: sid, surface: arrival.surface, replied: false, turn: turn, work: work)
                            await afterReply.start()
                        }
                    }
                }
                return true
            } catch {
                await Self.reportTranscriptWriteFailure(
                    label: "steeringOffer",
                    path: self.dataRoot,
                    error: error,
                    userText: """
                        Couldn't save your message to the transcript, so the turn in progress didn't take it; it runs as its own \
                        turn next.
                        """,
                    onNotice: noticeSink,
                 turn: turn)
                return false
            }
            }
        }
        structured.steeringToken = try await ChatTurnSteering.shared.openTurn(
            sessionId: resolvedSession, turnId: turn.id, dataRoot: dataRoot,
            door: turn.replyRoute ?? TurnEnvelope.current(turn: turn, surface: surface).deliveryRoute,
            persist: steeringPersister, joined: { ask.joined($0) }, turn: turn)
        return (attachmentInput, imageBlocks, modelMessage, ask)
    }

    private func admitContext(_ structured: StructuredTurnCall, imageBlocks: [LLMContentBlock], modelMessage: String,
                              answer: Experience.Obligation?, turn: Turn) async throws -> (TurnContext, ContextStageTrace) {
        let (message, surface, fileAccess) = (structured.message, structured.surface, structured.fileAccess)
        let (resolvedSession, runId, boundTurnId) = (structured.resolvedSession, structured.runId, structured.boundTurnId)
        let workTitle = String(TurnTraceRedactor.redactText(message)
            .split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(96) ?? "".prefix(96))
        TurnTraceBus.fire(TurnTraceEvent(
            turnId: boundTurnId, kind: "work.identified", sessionId: resolvedSession,
            surface: surface, payload: .object(["title": .string(workTitle),
                "workIdentity": turn.envelope?.workIdentity.map(JSONValue.string) ?? .null]),
            turn: turn
        ), on: turnTraceBus)
        TurnLifecycleTelemetry.emit(
            .turnAccepted,
            surface: surface,
            sessionId: resolvedSession,
            observedBy: "structured_stream.entry",
            turnId: boundTurnId,
            on: turnTraceBus,
            turn: turn
        )
        var preparationTrace = ContextStageTrace(turn: turn)
        preparationTrace.setLabel("arrival.path", structured.arrivalPath)
        preparationTrace.setCount("arrival.transcriptUs", structured.arrivalUs)
        let checkpointStart = DispatchTime.now().uptimeNanoseconds
        if turn.resumingCheckpoint == nil {
            try await retainOpeningCheckpoint(message: message, session: resolvedSession, surface: surface, fileAccess: fileAccess, turn: turn)
        }
        preparationTrace.record(.checkpoint, since: checkpointStart)
        guard let admission = turn.admission, let effort = admission.reasoningEffort else {
            throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
        }
        var opening = TurnContext(surface: surface, personaDocs: [:], personaFingerprint: "", recalled: [],
            modelId: admission.model, reasoningEffort: effort, providerId: admission.provider, serviceTier: admission.serviceTier,
            toolsAvailable: [], userMessage: modelMessage, imageBlocks: imageBlocks, turnReach: TurnReach())
        opening.answerObligation = answer
        return (opening, preparationTrace)
    }

    private func retainOpeningCheckpoint(message: String, session: String, surface: String, fileAccess: String, turn: Turn) async throws {
        guard let root = engine.remPinsDataRoot,
              let saved = try TurnEngine.continuation(dataRoot: root, runId: turn.run, sessionId: session, surface: surface,
                  userMessage: message, fileAccess: fileAccess, capabilityProfile: continuationCapabilityProfile, turn: turn) else { return }
        if let batch = MindStream.boundThoughtID(turn) {
            let retained = TurnTraceEvent(turnId: turn.id, kind: "attention.opening_retained", sessionId: session, surface: surface, turn: turn)
            try await turnTraceBus.deliverOnce(retained, transitionId: "attention.opening_retained:" + batch)
        }
        let record = try TurnEngine.checkpoint(saved, turnId: turn.id, sessionId: session, executing: turn)
        _ = TurnCheckpointWriter.persist(record, dataRoot: root)
    }

    private func prepareStructuredContext(message: String, persona: String?, session resolvedSession: String, turn: Turn, work: ChatTurnWork,
                                          attachmentInput: TurnAttachmentInput, opening: TurnContext,
                                          trace: ContextStageTrace, fromUser: Bool) async throws -> LazyContextBox.Prepared {
        let (surface, runId, boundTurnId) = (opening.surface, turn.run, turn.id)
        var preparationTrace = trace
        async let cognitiveProjectionTask = try prepareCognitiveTurnProjection(
            surface: surface,
            userMessage: message,
            sessionId: resolvedSession,
            fromUser: fromUser,
         turn: turn)

        let historyStart = DispatchTime.now().uptimeNanoseconds
        let built = try await TurnTraceContext.$bus.withValue(turnTraceBus) {
            try await TurnTraceContext.$turnId.withValue(boundTurnId) {
                try await engine.buildTurnContextWithHistory(
                    surface: surface,
                    userMessage: opening.userMessage,
                    sessionId: resolvedSession,
                    historyLimit: historyLimit,
                    historyReader: history,
                    personaOverride: persona,
                    excludeHistoryRunId: runId,
                    imageBlocks: opening.imageBlocks,
                    queryUserMessage: attachmentInput.queryUserMessage,
                    startedNs: historyStart,
                 turn: turn, work: work)
            }
            }
        guard let built else {
            throw ToolFailureError("The turn's context did not finish preparing.", effects: .none)
        }
        let historyEnd = DispatchTime.now().uptimeNanoseconds
        let threadedCtx = built.context
        preparationTrace.record(.historyContext, since: historyStart, until: historyEnd)
        preparationTrace.record(.historyBuild, since: historyStart, until: built.closedNs, of: .historyContext)
        preparationTrace.record(.historyContextReturn, since: built.closedNs, until: historyEnd, of: .historyContext)
        let cognitionJoinStart = DispatchTime.now().uptimeNanoseconds
        let cognitiveProjection = try await cognitiveProjectionTask
        preparationTrace.record(.cognitionJoin, since: cognitionJoinStart)
        let appendStart = DispatchTime.now().uptimeNanoseconds
        let threadedCtxWithCognition = await Self.contextByAppendingCognitiveCapsule(
            to: threadedCtx,
            projection: cognitiveProjection?.projection
        )
        let providerCtx = Self.applyLazyToolFilter(to: threadedCtxWithCognition)
        preparationTrace.record(.cognitiveAppend, since: appendStart)
        _ = TurnTraceContext.$bus.withValue(turnTraceBus) {
            TurnTraceContext.$turnId.withValue(boundTurnId) {
                preparationTrace.emit(kind: "turn.preparation.summary", surface: surface)
            }
        }
        Self.traceFinalToolContract(
            turnId: boundTurnId,
            wire: providerCtx.toolSchemas,
            surface: surface,
            turn: turn, work: work)
        return .init(context: providerCtx, projection: cognitiveProjection)
    }

    private func runStructuredTurn(
        _ structured: StructuredTurnCall, turn: Turn, work: ChatTurnWork, ask: TurnAsk, gated: any ToolDispatchClient,
        context: LazyContextBox
    ) async throws -> ProducedChatTurn {
        let (message, surface, fileAccess, resolvedSession) = (structured.message, structured.surface,
            structured.fileAccess, structured.resolvedSession)
        let (runId, boundTurnId, noticeSink, progress) = (structured.runId, structured.boundTurnId,
            structured.noticeSink, structured.progress)
        let (outputMilestoneGate, loopObservation, replyChoices) = (structured.outputMilestoneGate,
            structured.loopObservation, structured.replyChoices)
        let (cancelFlagPath, origin) = (structured.cancelFlagPath, structured.origin)
        let receiptWriter = ToolReceiptWriter(
            client: self, sessionId: resolvedSession, runId: runId, surface: surface,
            laneLabel: "", onNotice: noticeSink
        )
        let effectiveProgress = ToolProgress { event, receipt, invocationID in
            let redactedEvent = Self.redactedProgressEvent(event)
            if let receipt {
                await receiptWriter.write(receipt)
            }
            if case .delta = redactedEvent,
               await outputMilestoneGate.claim() {
                TurnLifecycleTelemetry.emit(
                    .surfaceOutputEnqueued,
                    surface: surface,
                    sessionId: resolvedSession,
                    observedBy: "structured_stream.progress",
                    turn: turn
                )
            }
            await self.observeCognitiveProgressEvent(
                sessionId: resolvedSession,
                runId: runId,
                surface: surface,
                event: redactedEvent, turn: turn.with(\.invocationID, invocationID)
            )
            if case .delta(let text) = redactedEvent {
                self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, .delta(text))
            } else {
                self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, .progress(redactedEvent))
            }
            await progress(redactedEvent)
        }

        let result: TurnEngineResult
        result = try await holding(turn.with(\.afterTurnOrigin, origin)) { turn in
            return try await holding(turn.with(\.replyChoices, replyChoices)) { turn in
            try await holding(turn.with(\.observation, loopObservation)) { turn in
            try await TurnTraceContext.$bus.withValue(turnTraceBus) {
            try await TurnTraceContext.$turnId.withValue(boundTurnId) {
            try await holding(turn.with(\.offeredTools, nil)) { turn in
            try await holding(turn.with(\.settingRequestEvidence, { [self] setting, value, currentValue, quote in
                let heard = await Self.requestHeard(quote, setting: setting, message: message, surface: surface, session: resolvedSession,
                                                    dataRoot: dataRoot, turn: turn)
                guard heard.readable else { return heard.current ? false : nil }
                guard heard.found else { return nil }
                guard case .bool = value else { return false }
                return heard.current && value != currentValue && heard.lastChange?["decided_by"] == .string("agent")
                    && heard.lastChange?["old_value"] == value && heard.lastChange?["new_value"] == currentValue
            }).with(\.personsAsk, { [self] in
                await Self.personsAsk(message: message, surface: surface, session: resolvedSession, dataRoot: dataRoot, ask: ask, turn: turn)
            })) { turn in
                var call = LLMCall(turn: turn, surface: surface, purpose: "other").with(\.conversationRequest, true)
                if resolvedSession != Attention.stream, turn.origin?.surface != Attention.stream {
                    call.replyPresentation = StandingBotContinuity.isHelperTurn(turn: turn) ? .helper : .conversation
                }
                return try await engine.executeTurnWithStreamingToolLoop(
                        surface: surface,
                        userMessage: message,
                        sessionId: resolvedSession,
                        runId: runId,
                        llm: llm,
                        tools: gated,
                        context: context,
                        progress: effectiveProgress,
                        onDelivery: { await self.commitDeliveredCognitiveTurnProjection(context.opened?.projection, turn: turn) },
                        cancelFlagPath: cancelFlagPath,
                        fileAccess: fileAccess,
                        capabilityProfile: continuationCapabilityProfile, turn: turn, work: work,
                        call: call
                    )
            }
            }
            }
            }
            }
            }
        }
        return ProducedChatTurn(result: result, context: context.opened?.context,
            attachments: ChatGeneratedImageArtifacts.attachments(
                from: result.toolDispatches, chosen: replyChoices.paths(for: turn), dataRoot: dataRoot),
            answerID: turn.replyRow?.messageId(turn: boundTurnId, session: resolvedSession) ?? UUID().uuidString,
            cognitiveProjection: context.opened?.projection)
    }

    final class StructuredTurnCall {
        let message: String
        let attachments: [MultimodalAttachment]
        let persona: String?
        let surface: String
        let suppressUserAppend: Bool
        var arrivalPath = ""
        var missingUserRow: HiddenInputWithoutRow?
        var arrivalUs: Int64 = 0
        let fileAccess: String
        let resolvedSession: String
        let runId: String
        let boundTurnId: String
        let heardID: String
        let cancelFlagPath: URL
        fileprivate var settlement: SettlementTicket? = SettlementTicket("structured chat")
        let outputMilestoneGate: TurnLifecycleFirstOutputGate
        let loopObservation: ToolLoopTraceObservation
        let replyChoices: ReplyChoices
        let noticeSink: @Sendable (String, String) async -> Void
        let progress: TurnEventSink
        var origin: AfterTurnOrigin?
        var partialContext: TurnContext?
        var steeringToken: UUID?

        init(message: String, attachments: [MultimodalAttachment], persona: String?, surface: String,
             suppressUserAppend: Bool, fileAccess: String, resolvedSession: String, runId: String, boundTurnId: String,
             heardID: String, cancelFlagPath: URL, outputMilestoneGate: TurnLifecycleFirstOutputGate,
             loopObservation: ToolLoopTraceObservation, replyChoices: ReplyChoices,
             noticeSink: @escaping @Sendable (String, String) async -> Void, progress: @escaping TurnEventSink) {
            self.message = message
            self.attachments = attachments
            self.persona = persona
            self.surface = surface
            self.suppressUserAppend = suppressUserAppend
            self.fileAccess = fileAccess
            self.resolvedSession = resolvedSession
            self.runId = runId
            self.boundTurnId = boundTurnId
            self.heardID = heardID
            self.cancelFlagPath = cancelFlagPath
            self.outputMilestoneGate = outputMilestoneGate
            self.loopObservation = loopObservation
            self.replyChoices = replyChoices
            self.noticeSink = noticeSink
            self.progress = progress
        }
    }
}
