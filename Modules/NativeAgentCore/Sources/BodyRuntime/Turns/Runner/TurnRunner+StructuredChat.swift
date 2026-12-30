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
// Blueprint: | `TurnRunner+StructuredChat.swift` | Run structured chat with current helper notebook access and hand its outcome to settlement |

extension TurnRunner {
    func executeStructuredChatStreaming(
        message: String,
        sessionId resolvedSession: String,
        route: @escaping @Sendable () async throws -> ModelAdmission,
        fileAccess: String,
        attachments: [MultimodalAttachment],
        persona: String?,
        surface: String,
        suppressUserAppend: Bool,
        progress: TurnEventSink?,
        turn: Turn, work: ChatTurnWork, admissionCheck: Result<Void, any Error>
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
        let answerID = turn.replyRow?.messageId(turn: boundTurnId, session: resolvedSession) ?? UUID().uuidString
        var acceptedTurn = turn.with(\.session, resolvedSession)
        acceptedTurn.fileAccess = requestedFileAccess
        acceptedTurn.fileAccess = fileAccess
        if !suppressUserAppend { acceptedTurn.rows.hiddenInput = nil }
        acceptedTurn.rows.hiddenInput?.persona = persona
        acceptedTurn[HeardPromises.self] = HeardPromises(dataRoot, session: resolvedSession)
        acceptedTurn[SettledDocuments.self] = SettledDocuments()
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
        let replyChoices = ReplyChoices { [liveTurns = self.liveTurns] shown in
            let event = TurnStreamEvent.shown(ChatGeneratedImageArtifacts.attachments(shown))
            liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, answer: answerID, .progress(event))
            await progress(event)
        }
        let structured = StructuredTurnCall(message: message, attachments: attachments, persona: persona,
            surface: surface, suppressUserAppend: suppressUserAppend, fileAccess: fileAccess, route: route,
            resolvedSession: resolvedSession, runId: runId, boundTurnId: boundTurnId, answerID: answerID, heardID: heardID,
            cancelFlagPath: cancelFlagPath, outputMilestoneGate: outputMilestoneGate,
            loopObservation: loopObservation, replyChoices: replyChoices, noticeSink: noticeSink, progress: progress)
        let outcome: Result<ProducedChatTurn, any Error>
        turn[HeardPromises.self]?.enter(turn)
        do {
        try admissionCheck.get()
        let admittedAt = clock()
        await ChatTurnSteering.shared.noteTurnActivity(for: dataRoot, at: admittedAt)
        var envelope = TurnEnvelope.current(turn: turn, surface: surface)
        envelope.answerExperienceID = heardID
        outcome = .success(try await executeStructuredTurn(structured, turn: turn.with(\.envelope, envelope), work: work))
        } catch {
            if ChatCancelFlag.readFailure(cancelFlagPath) != nil { outcome = .failure(CancellationError()) }
            else if case .streamCancelled = error as? TurnEngineError { outcome = .failure(CancellationError()) }
            else { outcome = .failure(error) }
        }
        let (origin, partialContext, steeringToken) = (structured.origin, structured.partialContext,
            structured.steeringToken)
        let admission = structured.admitted ?? turn.admission
        let (model, reasoningEffort) = (admission?.model ?? "", admission?.reasoningEffort ?? "")
        var envelope = TurnEnvelope.current(turn: turn, surface: surface)
        envelope.answerExperienceID = heardID
        let settlementTurn = turn.with(\.envelope, envelope).with(\.admission, admission)
            .with(\.afterTurnOrigin, origin).with(\.notices, noticeSink)
        let closeSteering = turn.admissionToken == nil
        guard let settlement = structured.settlement.take() else { preconditionFailure("Structured chat already settled") }
        let result = try await settlement.settle { [self, settlementTurn, work, partialContext, steeringToken, model, reasoningEffort] in
            try await TurnTraceContext.$bus.withValue(turnTraceBus) {
                await TurnTraceContext.$turnId.withValue(settlementTurn.id) {
                    let saved = await self.settleStructuredChatTurn(
                        outcome, observation: loopObservation, context: partialContext,
                        message: message, sessionId: resolvedSession, runId: runId, turnId: boundTurnId, answerID: answerID,
                        heardID: heardID, model: model, reasoningEffort: reasoningEffort, persona: persona,
                        surface: surface, shown: replyChoices.selections(for: settlementTurn),
                        cancelFlagPath: cancelFlagPath,
                        outputMilestoneGate: outputMilestoneGate, noticeSink: noticeSink,
                        turn: settlementTurn, work: work)
                    if closeSteering {
                        await ChatTurnSteering.shared.closeTurn(sessionId: resolvedSession, token: steeringToken)
                    }
                    await settlementTurn[HeardPromises.self]?.finish(judgment: false)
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
        var turn = turn
        if structured.suppressUserAppend, turn.rows.replacementUserMessageID != nil || turn.rows.replacementAssistantMessageID != nil {
            let read = try await history.standing(structured.resolvedSession).value?.replay
            let rows = read?.messages ?? []
            let question: HistoryChatMessage?
            if let answer = turn.rows.replacementAssistantMessageID {
                guard let original = read?.question(before: answer, heardBy: structured.runId),
                      turn.rows.replacementUserMessageID == nil || original.savedMessageID == turn.rows.replacementUserMessageID else {
                    throw ChatOrchestrationError.underlying("The conversation changed before I could answer again.")
                }
                question = original
                turn.rows.replacementUserMessageID = original.savedMessageID
            } else {
                question = rows.first { $0.role == "user" && $0.savedMessageID == turn.rows.replacementUserMessageID }
            }
            if turn.rows.hiddenInput?.inHand == nil, let question, let held = try InHand.recorded(in: question.opened()["metadata"]?.objectValue), held.spot != nil {
                turn.rows.replacementUserMessageID = question.savedMessageID
                turn.rows.inHand = held
            }
        }
        let ask = try await openStructuredTurn(structured, turn: turn, work: work)
        if let origin = structured.origin { turn.messageAttribution = origin.attribution }
        if structured.missingUserRow != nil || turn[HiddenInputWithoutRow.self] != nil {
            turn[HiddenInputWithoutRow.self] = structured.missingUserRow
        }
        let (checkpointNs, opening) = try await announce(structured, turn: turn)
        try await MindStream.admitThought(turn)
        let fromUser = turn.messageAttribution.map { $0.speaker == .owner }
            ?? Self.isUsersTurn(surface: structured.surface, sessionId: structured.resolvedSession, dataRoot: dataRoot, turn: turn)
        if fromUser { UserTurnStamp.record(&turn, door: structured.surface) }
        turn[HeldNote.self] = HeldNote()
        var resumed = work.resumed, journal = work.journal
        while true {
            let expected = turn.admission
            let admission: ModelAdmission
            do { admission = try await standingAdmission(structured, turn: turn) }
            catch {
                if work.journal == nil, let journal {
                    let goesOn = ChatCancelFlag.interruptedForRestart(structured.cancelFlagPath)
                    await settle {
                        do { try await journal.finish(state: goesOn ? .ready : .canceled, reply: "", reason: goesOn ? "turn_interrupted" : "canceled") }
                        catch { nativeLog("The task a held turn carried was not settled: %@", error.localizedDescription) }
                    }
                }
                throw error
            }
            if admission != expected {
                let progress = turn.resumingCheckpoint ?? opening
                try await move(&turn, &resumed, to: admission, session: structured.resolvedSession, progress: progress)
            }
            turn.admission = admission
            structured.admitted = admission
            let input = try await arrivalInput(structured, turn: turn)
            if journal == nil, let root = engine.remPinsDataRoot,
               let record = try TurnEngine.continuation(dataRoot: root, runId: structured.runId, sessionId: structured.resolvedSession,
                   surface: structured.surface, userMessage: structured.message, fileAccess: structured.fileAccess,
                   capabilityProfile: continuationCapabilityProfile, turn: turn) {
                journal = DeskContinuationTurn(store: DeskStore(dataRoot: root), record: record)
            }
            do {
                return try await withSessionContextMeasurement(sessionId: structured.resolvedSession, surface: structured.surface,
                    turn: turn, work: work.with(\.resumed, resumed)) { [turn, input, journal] measured in
                    try await think(structured, input: input, ask: ask, checkpointNs: checkpointNs, fromUser: fromUser,
                        turn: turn, work: measured, journal: journal)
                }
            } catch let moved as TurnEngine.ProviderMove {
                try await move(&turn, &resumed, to: moved.admission, session: structured.resolvedSession, progress: moved.progress)
            } catch let moved as ProviderHold.Moved {
                let progress = turn.resumingCheckpoint ?? opening
                try await move(&turn, &resumed, to: moved.admission, session: structured.resolvedSession, progress: progress)
            }
        }
    }

    private func think(_ structured: StructuredTurnCall, input: ArrivalInput, ask: TurnAsk, checkpointNs: UInt64, fromUser: Bool,
                       turn: Turn, work: ChatTurnWork, journal: DeskContinuationTurn?) async throws -> ProducedChatTurn {
        let gated = makeTracedGatedDispatcher(fileAccess: structured.fileAccess, verifiedSessionId: structured.resolvedSession, work: work)
        let (opening, trace) = try openingContext(structured, input: input, answer: ask.answer, checkpointNs: checkpointNs, turn: turn)
        let (message, persona, session) = (structured.message, structured.persona, structured.resolvedSession)
        let context = LazyContextBox(opening: opening) { [self] in
            try await prepareStructuredContext(message: message, persona: persona, session: session, turn: turn, work: work,
                attachmentInput: input.attachments, opening: opening, trace: trace, fromUser: fromUser)
        }
        if turn.originPrincipal == "person" || fromUser { context.start() }
        do {
            let result = try await runStructuredTurn(structured, turn: turn, work: work.with(\.journal, journal), ask: ask, gated: gated, context: context)
            await context.finish()
            return result
        } catch {
            await context.finish()
            structured.partialContext = context.opened?.context
            throw error
        }
    }

    private typealias ArrivalInput = (attachments: TurnAttachmentInput, modelMessage: String, settledMessage: String?)

    private func arrivalInput(_ structured: StructuredTurnCall, turn: Turn) async throws -> ArrivalInput {
        let (message, attachments, runId) = (structured.message, structured.attachments, structured.runId)
        let attachmentInput = try await TurnEngine.untilStopped(structured.cancelFlagPath) { [dataRoot] in
            try await Self.turnAttachmentInput(turn: turn, message: message, attachments: attachments, limit: turn.admittedPictureLimit, dataRoot: dataRoot,
                                               queryUserMessage: turn.queryUserMessage, runId: runId,
                                               inHand: turn.rows.inHand ?? turn.rows.hiddenInput?.inHand, beside: turn.beside)
        }
        var modelMessage = attachmentInput.userMessage
        var settledMessage = attachmentInput.settledMessage
        if let budget = turn.tokenBudget {
            let helperInstructions = try turn.workingHelper.map {
                try BotChatContract.standingInstructions(for: $0, canLearn: !turn.untrustedSteering)
            }
            if let helperInstructions {
                let opening = try [helperInstructions, BotChatContract.runInstructions(budget), "Message for this turn:\n"].joined(separator: "\n\n")
                modelMessage = opening + modelMessage
                settledMessage = settledMessage.map { opening + $0 }
            }
        }
        return (attachmentInput, modelMessage, settledMessage)
    }

    private func openStructuredTurn(_ structured: StructuredTurnCall, turn: Turn, work: ChatTurnWork) async throws -> TurnAsk {
        let (message, attachments, persona, surface) = (structured.message, structured.attachments,
            structured.persona, structured.surface)
        let (suppressUserAppend, resolvedSession, runId, boundTurnId) = (structured.suppressUserAppend,
            structured.resolvedSession, structured.runId, structured.boundTurnId)
        let (heardID, noticeSink) = (structured.heardID, structured.noticeSink)
        let transcriptStart = DispatchTime.now().uptimeNanoseconds
        if !suppressUserAppend {
            var opening = turn
            opening[MessageDelivery.Taken.self] = true
            structured.origin = try await appendArrivalRow(
                message: message, sessionId: resolvedSession, surface: surface,
                runId: runId, attachments: attachments, persona: persona, turn: opening)
            structured.arrivalPath = "appendOrVerify"
        } else {
            let rows = turn.rows
            let consumed = try await consumeEnqueuedMessage(sessionId: resolvedSession, runId: runId, reader: heardID,
                hidden: rows.hiddenInput != nil && rows.replacementUserMessageID == nil
                    && rows.replacementAssistantMessageID == nil && rows.questionRunID == nil
                    && rows.pinnedUserMessageID == nil && turn.resumingCheckpoint == nil)
            structured.origin = consumed.origin
            structured.missingUserRow = consumed.missing
            structured.arrivalPath = consumed.cleared ? "queued" : "lookup"
        }
        structured.arrivalUs = Int64(clamping: (DispatchTime.now().uptimeNanoseconds &- transcriptStart) / 1_000)
        let attribution = structured.origin.map(\.attribution) ?? turn.messageAttribution
        let speaker = attribution?.heardFrom ?? turn.originPrincipal
        var evidence = (structured.origin.map { [Self.transcriptRef(resolvedSession, $0.messageId)] } ?? [])
            + [.init(source: "door", id: turn.arrivalSurface(authorizing: surface))]
        if speaker == "self", turn.origin?.authored == .agent, turn.origin?.replyTo == nil {
            evidence.append(.init(source: "speaker", id: speaker))
        }
        var heard = Experience(id: heardID, kind: .heard, cause: turn.causes, evidence: evidence,
            addressedTo: ["self"], owes: ["answer": .init(to: "conversation:" + resolvedSession)],
            steeredBy: turn.steeringStamp())
        heard.attribution = attribution
        heard.heardAccess = turn.fileAccessCeiling
        let correlation = turn.replyRoute?.correlationId
        var heardWrites: [ExperienceStore.Write] = []
        if heardID == boundTurnId {
            let face = Self.face(message, attachments, from: speaker)
            let link = attribution?.speaker == .owner ? MessageDelivery.answering(turn.rows.inHand) : nil
            var changes: [ExperienceStore.Change] = [.face(face)]
            if let link { changes.append(.evidence(link)) }
            heardWrites += [.begin(heard), .append(changes, to: heardID)]
            if let attribution, attribution.isCorrespondent {
                heard.at = NativeTimestampFormat.fractionalZulu(Date())
                heard.face = face
                if let link { heard.evidence.append(link) }
                turn[HeardPromises.self]?.take(heard, opening: true)
            }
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
                    return try await self.retainOpeningCheckpoint(message: arrival.words, session: sid, surface: arrival.surface,
                        fileAccess: DoorPipeline.sharedFileAccess(fileAccess), turn: offer.turn) != nil
                } catch {
                    nativeLog("TurnRunner: %@ was not held for steering: %@", MindStream.thoughtID(offer.turn.run), error.localizedDescription)
                    return false
                }
            }
            return await holding(offer.turn) { turn in
            do {
                let steeringOrigin: AfterTurnOrigin?
                if arrival.row == .saved {
                    steeringOrigin = try await self.consumeEnqueuedMessage(sessionId: sid, runId: turn.run, reader: nil).origin
                }
                else {
                    steeringOrigin = try await self.enqueueSteeringMessage(message: arrival.words, sessionId: sid, surface: arrival.surface,
                        attachments: arrival.attachments, turn: turn)
                }
                if steeringOrigin?.attribution?.speaker == .owner {
                    var joined = turn
                    UserTurnStamp.record(&joined, door: arrival.surface)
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
        return ask
    }

    private func announce(_ structured: StructuredTurnCall, turn: Turn) async throws -> (UInt64, TurnCheckpoint?) {
        let (message, surface, fileAccess) = (structured.message, structured.surface, structured.fileAccess)
        let (resolvedSession, boundTurnId) = (structured.resolvedSession, structured.boundTurnId)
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
        let checkpointStart = DispatchTime.now().uptimeNanoseconds
        var opening = turn.resumingCheckpoint
        if opening == nil {
            opening = try await retainOpeningCheckpoint(message: message, session: resolvedSession, surface: surface, fileAccess: fileAccess, turn: turn)
        }
        return (DispatchTime.now().uptimeNanoseconds &- checkpointStart, opening)
    }

    private func openingContext(_ structured: StructuredTurnCall, input: ArrivalInput, answer: Experience.Obligation?, checkpointNs: UInt64,
                                turn: Turn) throws -> (TurnContext, ContextStageTrace) {
        var preparationTrace = ContextStageTrace(turn: turn)
        preparationTrace.setLabel("arrival.path", structured.arrivalPath)
        preparationTrace.setCount("arrival.transcriptUs", structured.arrivalUs)
        preparationTrace.record(.checkpoint, nanoseconds: checkpointNs)
        guard let admission = turn.admission, let effort = admission.reasoningEffort else {
            throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
        }
        var opening = TurnContext(surface: structured.surface, personaDocs: [:], personaFingerprint: "", recalled: [],
            modelId: admission.model, reasoningEffort: effort, providerId: admission.provider, serviceTier: admission.serviceTier,
            toolsAvailable: [], userMessage: input.modelMessage, imageBlocks: input.attachments.imageBlocks, turnReach: TurnReach())
        opening.answerObligation = answer
        opening.settledMessage = input.settledMessage
        return (opening, preparationTrace)
    }

    private func retainOpeningCheckpoint(message: String, session: String, surface: String, fileAccess: String, turn: Turn) async throws -> TurnCheckpoint? {
        guard let root = engine.remPinsDataRoot,
              let saved = try TurnEngine.continuation(dataRoot: root, runId: turn.run, sessionId: session, surface: surface,
                  userMessage: message, fileAccess: fileAccess, capabilityProfile: continuationCapabilityProfile, turn: turn) else { return nil }
        let record = try TurnEngine.checkpoint(saved, turnId: turn.id, sessionId: session, executing: turn)
        guard TurnCheckpointWriter.persist(record, dataRoot: root) == nil else { return nil }
        if let batch = MindStream.boundThoughtID(turn) {
            let retained = TurnTraceEvent(turnId: turn.id, kind: "attention.opening_retained", sessionId: session, surface: surface, turn: turn)
            try await turnTraceBus.deliverOnce(retained, transitionId: "attention.opening_retained:" + batch)
        }
        return record
    }

    private static func expression(in documents: [String: String]) -> JSONValue {
        func written(_ name: String) -> Bool? {
            documents[name].map { $0.split(whereSeparator: \.isNewline).contains { !$0.hasPrefix("#") && $0.contains { !$0.isWhitespace } } }
        }
        guard let role = written("SOUL"), let voice = written("VOICE") else { return .object([:]) }
        return .object(["established": .bool(role && voice), "voiced": .bool(voice)])
    }

    private func prepareStructuredContext(message: String, persona: String?, session resolvedSession: String, turn: Turn, work: ChatTurnWork,
                                          attachmentInput: TurnAttachmentInput, opening: TurnContext,
                                          trace: ContextStageTrace, fromUser: Bool) async throws -> LazyContextBox.Prepared {
        let (surface, runId, boundTurnId) = (opening.surface, turn.run, turn.id)
        var preparationTrace = trace
        let (contexts, ready) = AsyncStream<TurnContext>.makeStream()
        defer { ready.finish() }
        async let cognitiveProjectionTask = try prepareCognitiveTurnProjection(
            surface: surface,
            userMessage: message,
            sessionId: resolvedSession,
            fromUser: fromUser,
            history: { cares, soundAt in
                for await context in contexts {
                    let sound = soundAt.flatMap { context.sound(at: $0, in: resolvedSession, message: attachmentInput.queryUserMessage, turn: turn) }
                    return (await LivedMomentContext.reminders(in: context, among: cares), sound)
                }
                return (([], []), nil)
            },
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
        ready.yield(built.context)
        let historyEnd = DispatchTime.now().uptimeNanoseconds
        var threadedCtx = built.context
        threadedCtx.settledMessage = opening.settledMessage
        if fromUser, turn.workingHelper == nil, !turn.untrustedSteering {
            threadedCtx.turnReach.expression = Self.expression(in: threadedCtx.personaDocs)
        }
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
        let (runId, boundTurnId, answerID, noticeSink, progress) = (structured.runId, structured.boundTurnId,
            structured.answerID, structured.noticeSink, structured.progress)
        let (outputMilestoneGate, loopObservation, replyChoices) = (structured.outputMilestoneGate,
            structured.loopObservation, structured.replyChoices)
        let (cancelFlagPath, origin) = (structured.cancelFlagPath, structured.origin)
        let effectiveProgress = ToolProgress { event, receipt, invocationID in
            let redactedEvent = Self.redactedProgressEvent(event)
            if let receipt {
                await self.persistToolReceipt(receipt, sessionId: resolvedSession, runId: runId, surface: surface, onNotice: noticeSink)
            }
            if case .delta(let words) = redactedEvent, words.contains(where: { !$0.isWhitespace }),
               await outputMilestoneGate.said(words) {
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
                event: redactedEvent, invocationID: invocationID, turn: turn
            )
            if case .delta(let text) = redactedEvent {
                self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, answer: answerID, .delta(text))
            } else {
                self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, answer: answerID, .progress(redactedEvent))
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
                call.asker = .init(run: runId, person: turn.originPrincipal == "person", since: turn.resumingCheckpoint?.acceptedAt, route: structured.route)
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
            attachments: ChatGeneratedImageArtifacts.attachments(replyChoices.selections(for: turn)),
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
        let route: @Sendable () async throws -> ModelAdmission
        var admitted: ModelAdmission?
        let resolvedSession: String
        let runId: String
        let boundTurnId: String
        let answerID: String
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
             suppressUserAppend: Bool, fileAccess: String, route: @escaping @Sendable () async throws -> ModelAdmission, resolvedSession: String, runId: String, boundTurnId: String, answerID: String,
             heardID: String, cancelFlagPath: URL, outputMilestoneGate: TurnLifecycleFirstOutputGate,
             loopObservation: ToolLoopTraceObservation, replyChoices: ReplyChoices,
             noticeSink: @escaping @Sendable (String, String) async -> Void, progress: @escaping TurnEventSink) {
            self.message = message
            self.attachments = attachments
            self.persona = persona
            self.surface = surface
            self.suppressUserAppend = suppressUserAppend
            self.fileAccess = fileAccess
            self.route = route
            self.resolvedSession = resolvedSession
            self.runId = runId
            self.boundTurnId = boundTurnId
            self.answerID = answerID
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
