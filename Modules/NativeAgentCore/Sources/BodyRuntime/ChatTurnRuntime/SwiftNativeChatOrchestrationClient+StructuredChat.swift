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
// Blueprint: | `SwiftNativeChatOrchestrationClient+StructuredChat.swift` | Execute and settle the structured chat transaction |

extension SwiftNativeChatOrchestrationClient {
    /// The one structured chat turn. Session delivery is mandatory to resolve;
    /// `progress` only adds an observer, and callers await the saved execution.
    func executeStructuredChatStreaming(
        message: String,
        sessionId: String?,
        model: String,
        reasoningEffort: String,
        fileAccess: String,
        attachments: [MultimodalAttachment],
        persona: String?,
        surface: String,
        suppressUserAppend: Bool,
        progress: TurnEventSink?,
        turn: Turn, work: ChatTurnWork
    ) async throws -> StructuredChatExecution {
        let persona = PersonaSelection.current() ?? persona
        let requestedFileAccess = fileAccess
        let fileAccess = DoorPipeline.sharedFileAccess(requestedFileAccess)
        // Each structured execution owns its served-version evidence, even when its caller has a ledger.
        return try await holding(work.with(\.senseReads, SenseTurnReads())) { work in
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && attachments.isEmpty {
            throw ChatOrchestrationError.emptyMessage
        }

        let resolvedSession = try Self.resolveSessionId(sessionId)
        // Transport and enqueue pins keep the canonical transcript identity stable before work starts, whether or not the user row already exists.
        let runId = turn.run
        let boundTurnId = turn.id
        var acceptedTurn = turn.with(\.session, resolvedSession)
        acceptedTurn.fileAccess = requestedFileAccess
        acceptedTurn.fileAccess = fileAccess
        // A thought may offer hidden steering but write its own opening row when it runs; that row remains its input owner.
        if !suppressUserAppend { acceptedTurn.rows.hiddenInput = nil }
        acceptedTurn.rows.hiddenInput?.persona = persona
        let turn = acceptedTurn
        return try await TurnTraceContext.$turnId.withValue(boundTurnId) {
        return try await SessionTurnDelivery.withDelivery(dataRoot: dataRoot, sessionID: resolvedSession,
            runID: runId, surface: surface, observer: progress, turn: turn, resolver: sessionDelivery) { progress in
        let noticeSink: @Sendable (String, String) async -> Void = { kind, text in
            await progress(.notice(kind: kind, text: text))
        }
        let heardID = suppressUserAppend ? turn.envelope?.answerExperienceID ?? boundTurnId : boundTurnId
        let cancelFlagPath = ChatCancelFlag.accept(
            dataRoot: dataRoot, sessionId: resolvedSession, runId: runId, turnId: boundTurnId)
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
        let admittedAt = clock()
        await ChatTurnSteering.shared.noteTurnActivity(for: dataRoot, at: admittedAt)
        // Reading intentions does not add their steering principals to the turn.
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
        // The effect has ended. Capture the settlement's identity explicitly: settle does not inherit task locals, and Stop cannot cancel this work.
        var envelope = TurnEnvelope.current(turn: turn, surface: surface)
        envelope.answerExperienceID = heardID
        let settlementTurn = turn.with(\.envelope, envelope)
            .with(\.afterTurnOrigin, origin).with(\.notices, noticeSink)
        let closeSteering = turn.admissionToken == nil
        let replyRowID = turn.replyRow?.messageId(turn: turn.id, session: resolvedSession)
        guard let settlement = structured.settlement.take() else { preconditionFailure("Structured chat already settled") }
        let settled = await settlement.settle { [self, settlementTurn, work, origin, partialContext, steeringToken] in
            await TurnTraceContext.$bus.withValue(turnTraceBus) {
                await TurnTraceContext.$turnId.withValue(settlementTurn.id) {
                    let saved = await self.settleStructuredChatTurn(
                        outcome, observation: loopObservation, context: partialContext,
                        message: message, sessionId: resolvedSession, runId: runId, turnId: boundTurnId, replyRowID: replyRowID,
                        heardID: heardID, model: model, reasoningEffort: reasoningEffort, persona: persona,
                        surface: surface, suppressUserAppend: suppressUserAppend, chosenPaths: replyChoices.paths(for: settlementTurn),
                        cancelFlagPath: cancelFlagPath,
                        outputMilestoneGate: outputMilestoneGate, noticeSink: noticeSink,
                        turn: settlementTurn, work: work)
                    ChatCancelFlag.finish(cancelFlagPath)
                    if closeSteering {
                        await ChatTurnSteering.shared.closeTurn(sessionId: resolvedSession, token: steeringToken)
                    }
                    return saved
                }
            }
        }
        let result = try settled.get()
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
        let (attachmentInput, imageBlocks, modelMessage, ask) = try await openStructuredTurn(structured, turn: turn, work: work)
        let gated = makeTracedGatedDispatcher(fileAccess: structured.fileAccess, verifiedSessionId: structured.resolvedSession, work: work)
        let (opening, trace) = try admitContext(structured, imageBlocks: imageBlocks, modelMessage: modelMessage, turn: turn)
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
        let attachmentInput = try await SwiftNativeTurnEngine.untilStopped(structured.cancelFlagPath) { [dataRoot] in
            try await Self.turnAttachmentInput(message: message, attachments: attachments, dataRoot: dataRoot,
                                               queryUserMessage: turn.queryUserMessage, runId: runId)
        }
        let imageBlocks = attachmentInput.imageBlocks
        var modelMessage = attachmentInput.userMessage
        if turn.execution?.transcriptRowKind == nil,
           let contract = turn.botContract {
            modelMessage = contract.instructions + "\n\nMessage for this turn:\n" + modelMessage
        }

        if !suppressUserAppend {
            structured.origin = try await appendArrivalRow(
                message: message, sessionId: resolvedSession, surface: surface,
                runId: runId, attachments: attachments, persona: persona, turn: turn)
        } else {
            structured.origin = try await consumeEnqueuedMessage(sessionId: resolvedSession, runId: runId)
        }
        let speaker = if let recorded = turn[HeardSpeaker.self], recorded.turnID == boundTurnId {
            recorded.principal
        } else {
            turn.originPrincipal
        }
        var evidence = (structured.origin.map { [Self.transcriptRef(resolvedSession, $0.messageId)] } ?? [])
            + [.init(source: "door", id: turn.arrivalSurface(authorizing: surface))]
        if speaker == "self", turn.origin?.authored == .agent, turn.origin?.replyTo == nil {
            evidence.append(.init(source: "speaker", id: speaker))
        }
        let heard = Experience(id: heardID, kind: .heard, evidence: evidence,
            addressedTo: ["self"], owes: ["answer": .init(to: "conversation:" + resolvedSession)],
            steeredBy: turn.steeringStamp())
        let correlation = turn.replyRoute?.correlationId
        ExperienceStore.record(dataRoot, heardID) { store in
            if heardID == boundTurnId {
                try await store.begin(heard)
                try await store.append([.face(Self.face(message, attachments, from: speaker))], to: heardID)
            }
            try await store.append([.progress("working"),
                .evidence(.init(source: "run", id: runId)),
                .evidence(.init(source: "runtime", id: ExperienceStore.processID))], to: heardID)
            if let correlation {
                try await store.append([.evidence(.init(source: "correlation", id: correlation))], to: heardID)
            }
        }
        let ask = TurnAsk(heard: heardID, continuing: heardID != boundTurnId, run: runId)
        // The arrival's own turn writes its row and appraisal: its sender, door and taint, never the working turn's.
        let steeringPersister: ChatTurnSteering.Persister = { [weak self] sid, offer in
            guard let self else { return false }
            let arrival = offer.arrival, enqueueRunID = offer.turn.run
            guard arrival.row != .hidden else { return true }
            return await holding(offer.turn) { turn in
            do {
                let steeringOrigin: AfterTurnOrigin?
                if arrival.row == .saved { steeringOrigin = try await self.consumeEnqueuedMessage(sessionId: sid, runId: turn.run) }
                else {
                    steeringOrigin = try await self.enqueueSteeringMessage(message: arrival.words, sessionId: sid, surface: arrival.surface,
                        attachments: arrival.attachments, turn: turn)
                }
                // A taken arrival never runs its own structured turn. Appraise its durable row without borrowing the working turn's reply.
                await holding(turn.with(\.afterTurnOrigin, steeringOrigin)) { turn in
                    await TurnTraceContext.$bus.withValue(self.turnTraceBus) {
                        await TurnTraceContext.$turnId.withValue(enqueueRunID) {
                            let afterReply = await self.engine.deferMemoryPromotion(
                                userMessage: arrival.words, assistantMessage: "", toolDispatches: [],
                                sessionId: sid, surface: arrival.surface, turn: turn, work: work)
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
                              turn: Turn) throws -> (TurnContext, ContextStageTrace) {
        var modelMessage = modelMessage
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
        let checkpointStart = DispatchTime.now().uptimeNanoseconds
        // Write the acceptance checkpoint before assembly so relaunch can recover the turn.
        // A failed write reaches the turn as evidence that restart recovery is unavailable; it does not end the answer.
        if turn.resumingCheckpoint == nil, let root = engine.remPinsDataRoot {
            let saved = try SwiftNativeTurnEngine.continuation(dataRoot: root, runId: runId, sessionId: resolvedSession, surface: surface,
                userMessage: message, fileAccess: fileAccess, capabilityProfile: continuationCapabilityProfile, turn: turn)
            if let saved, let unwritten = TurnCheckpointWriter.persist(
                SwiftNativeTurnEngine.checkpoint(saved, turnId: boundTurnId, sessionId: resolvedSession,
                    hiddenInput: turn.rows.hiddenInput), dataRoot: root) {
                modelMessage += "\n\n[" + unwritten + "]"
            }
        }
        preparationTrace.record(.checkpoint, since: checkpointStart)
        guard let admission = turn.admission, let effort = admission.reasoningEffort else {
            throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
        }
        return (TurnContext(surface: surface, personaDocs: [:], personaFingerprint: "", recalled: [],
            modelId: admission.model, reasoningEffort: effort, providerId: admission.provider, serviceTier: admission.serviceTier,
            toolsAvailable: [], userMessage: modelMessage, imageBlocks: imageBlocks, turnReach: TurnReach()), preparationTrace)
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
        // The builder's summary covers historyStart up to its close; the rest is the hop back onto this actor.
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
            }
            if case .writing(let writing) = redactedEvent, let writing {
                self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, .writing(writing.line))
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
                        call: LLMCall(turn: turn, surface: surface, purpose: "other").with(\.conversationRequest, true)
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
        /// Written the moment the turn makes each, so settlement reads them after a throw.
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
