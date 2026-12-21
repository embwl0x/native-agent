import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
import ProviderRouting
import MacNerves
import NativeAgentShared
// Blueprint: | `TurnRunner+TurnSettlement.swift` | Record saved answers and inline helper returns, stamp answer births including silence and preserve terminal evidence |

extension TurnRunner {
    static func transcriptRef(_ session: String, _ messageID: String) -> Experience.Ref {
        .init(source: "chat/messages/\(session).jsonl", id: messageID)
    }

    static func face(_ words: String, _ attachments: [MultimodalAttachment], from: String? = nil) -> Experience.Face {
        .init(words: TurnTraceRedactor.redactText(words), artifacts: attachments.compactMap { attachment in
            attachment.path.map { Experience.Ref(source: $0, id: attachment.id) } }, from: from)
    }

    static func recordAnswer(runID: String, heardID: String, evidence: Experience.Ref?, state: TurnEngineResult.TerminalState,
                             dataRoot: URL, words: String, attachments: [MultimodalAttachment], steeredBy: [String]?,
                             conversation: (session: String, turn: String)? = nil, silence: String? = nil,
                             lifeReading: Experience.LifeReading? = nil) async {
        let id = Experience.answer(run: runID)
        let answerEvidence = silence.map { Experience.Ref(source: "silence", id: $0) } ?? evidence
        var answer = Experience(id: id, kind: .answer, cause: [heardID], evidence: answerEvidence.map { [$0] } ?? [],
            face: silence == nil ? face(words, attachments) : nil,
            addressedTo: silence == nil ? conversation.map { ["conversation:" + $0.session] } ?? [] : [], steeredBy: steeredBy)
        answer.lifeReading = lifeReading
        if silence != nil {
            if let conversation { answer.evidence.append(.init(source: "conversation", id: conversation.session)) }
            answer.outcome = .init(domain: "turn", status: state.rawValue)
        }
        var answerWrite: Task<Void, Never>?
        do {
            if silence == nil, let conversation,
               let checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: conversation.session, turnId: conversation.turn) {
                if let owed = checkpoint.owedDelivery(status: state.rawValue) {
                    answer.addressedTo.append(owed.to)
                    answer.owes[owed.key] = .init(to: owed.to)
                } else if let surface = checkpoint.replyRoute["surface"]?.stringValue, answerEvidence != nil,
                          let kind = AgentBridgeCompletionRoute.Kind(surface: surface),
                          kind == .local || kind == .callerResult && state == .completed {
                    var delivery = Experience.Obligation(to: "conversation:" + conversation.session)
                    delivery.phase = .accepted
                    delivery.evidence = answerEvidence
                    answer.owes["deliver:conversation"] = delivery
                }
            }
            answerWrite = ExperienceStore.record(dataRoot, id, [.begin(answer, once: true)])
        } catch {
            nativeLog("Answer %@ was not born: its turn checkpoint is unreadable and keeps its delivery: %@", id, error.localizedDescription)
        }
        var changes: [ExperienceStore.Change] = []
        if state == .waiting { changes.append(.progress("waiting")) } else { changes.append(.outcome(.init(domain: "turn", status: state.rawValue))) }
        if state == .completed {
            changes.append(.obligation(key: "answer", phase: .accepted, evidence: answerEvidence ?? .init(source: "experience", id: id)))
        } else if state != .waiting {
            changes.append(.letGo(key: "answer", reason: state == .stopped ? .cancelled : .failed))
        }
        let settled: [ExperienceStore.Write] = [.append(changes, to: heardID, open: true)]
        let heardWrite = if let silence {
            ExperienceStore.record(dataRoot, heardID, after: answerWrite,
                [ExperienceStore.Write.require(id, evidence: .init(source: "silence", id: silence))] + settled)
        } else {
            ExperienceStore.record(dataRoot, heardID, settled)
        }
        await answerWrite?.value
        await heardWrite.value
    }

    private static func expansions(_ receipt: JSONValue, tool: String, input: [String: JSONValue]) -> Int {
        let fields = receipt.objectValue ?? [:]
        let scripted = (fields["calls"]?.arrayValue ?? []).count {
            $0.objectValue?["call"]?.stringValue == "context.expand" && $0.objectValue?["status"]?.stringValue == "ok"
        }
        if tool == "app", let receipts = fields["receipts"]?.arrayValue {
            let steps = input["actions"]?.arrayValue ?? []
            return receipts.reduce(scripted) { count, child in
                guard case .int(let n)? = child.objectValue?["step"], n > 0, n <= steps.count else {
                    return count + expansions(child, tool: tool, input: [:])
                }
                return count + expansions(child, tool: tool, input: steps[Int(n) - 1].objectValue ?? [:])
            }
        }
        let action = tool == "app" ? (fields["action"] ?? input["action"])?.stringValue : ToolNameAliases.appAction(tool, input: input)
        return scripted + (action == "context.expand" && ChatToolOutcome.outputLooksSuccessful(receipt, verdict: ToolResult(receipt).outcome) ? 1 : 0)
    }

    func metacognitiveTerminalEvent(
        turnId: String,
        sessionId: String,
        surface: String,
        context: TurnContext?,
        result: TurnEngineResult,
        turn: Turn
    ) -> TurnTraceEvent {
        var failed = 0, expansions = 0, discovery = 0
        for dispatch in result.toolDispatches {
            let reply = ToolResult(dispatch.result)
            if !ChatToolOutcome.outputLooksSuccessful(reply.payload, verdict: reply.outcome),
               !ChatToolOutcome.isToolHandBack(dispatch.result), reply.outcome != .cancelled,
               !ChatToolOutcome.isWaitingOnPerson(reply.payload, verdict: reply.outcome) {
                failed += 1
            }
            expansions += Self.expansions(dispatch.result, tool: dispatch.name, input: dispatch.input)
            if dispatch.name == "app", dispatch.input["find"] != nil, dispatch.input["action"] == nil, reply.outcome != .cancelled {
                discovery += 1
            }
        }
        let terminalReason = result.resolvedTerminalReason(dataRoot: dataRoot)
        var payload: [String: JSONValue] = [
            "schema": .string("metacognition.observed.v1"),
            "status": .string(terminalReason.state.rawValue),
            "terminalReason": .string(terminalReason.rawValue),
            "loop": .string("streaming_tool_loop"),
            "modelUsed": .string(result.modelUsed),
            "turnElapsedMs": .int(Int64(max(0, result.elapsedMs))),
            "recalledMemoryCount": .int(Int64(result.recalledIds.count)),
            "toolDispatchCount": .int(Int64(result.toolDispatches.count)),
            "discoveryToolDispatchCount": .int(Int64(discovery)),
            "failedToolSlotCount": .int(Int64(failed)),
            "contextExpansionCount": .int(Int64(expansions)),
        ]
        payload.merge(ToolLoopTraceObservation.toolCounts(result.toolDispatches), uniquingKeysWith: { _, new in new })
        if let counters = result.loopCounters {
            payload.merge(counters.tracePayload, uniquingKeysWith: { _, new in new })
        }
        let observation = context.map(TurnEngineResult.TerminalObservation.init(context:))
        if let observation {
            payload["reasoningEffort"] = .string(observation.reasoningEffort)
            payload["toolSchemaCount"] = .int(Int64(observation.toolSchemaCount))
            payload["contextSource"] = .string(observation.contextSource)
            payload["contextSelectedAtomCount"] = .int(Int64(observation.contextSelectedAtomCount))
            payload["contextPacketCharacters"] = .int(Int64(observation.contextPacketCharacters))
            payload["contextExpandablePointerCount"] = .int(Int64(observation.contextExpandablePointerCount))
            if let walk = observation.contextAssociationWalkMicroseconds { payload["contextAssociationWalkMicroseconds"] = .int(Int64(walk)) }
        }
        return TurnTraceEvent(
            turnId: turnId,
            kind: "turn.terminal",
            sessionId: sessionId,
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
    }

    func turnFailedEvent(
        turnId: String, sessionId: String, surface: String, error: Error,
        observation: ToolLoopTraceObservation? = nil,
        turn: Turn
    ) -> TurnTraceEvent {
        let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        let terminalReason: TurnEngineResult.TerminalReason
        if [.authExpired, .codexCLISessionExpired, .routingUnavailable, .modelUnavailable].contains(ProviderFailure.classify(error)) {
            terminalReason = .providerRequired
        } else if case .streamInterrupted(let partial, _) = error as? TurnEngineError {
            terminalReason = partial.isEmpty ? .providerFailed : .providerInterrupted
        } else {
            terminalReason = .executionFailed
        }
        var payload = observation?.tracePayload ?? [:]
        payload["reason"] = .string(String(reason.prefix(200)))
        payload["status"] = .string(TurnEngineResult.TerminalState.failed.rawValue)
        payload["terminalReason"] = .string(terminalReason.rawValue)
        return TurnTraceEvent(
            turnId: turnId,
            kind: "turn.failed",
            sessionId: sessionId,
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
    }

    func turnCancelledEvent(
        turnId: String, sessionId: String, surface: String, location: String,
        observation: ToolLoopTraceObservation? = nil,
        turn: Turn
    ) -> TurnTraceEvent {
        var payload = observation?.tracePayload ?? [:]
        payload["status"] = .string(TurnEngineResult.TerminalState.stopped.rawValue)
        payload["terminalReason"] = .string(TurnEngineResult.TerminalReason.cancelled.rawValue)
        payload["where"] = .string(location)
        return TurnTraceEvent(
            turnId: turnId, kind: "turn.cancelled", sessionId: sessionId,
            surface: surface, payload: .object(payload),
            turn: turn
        )
    }

    func settleStructuredChatTurn(
        _ outcome: Result<ProducedChatTurn, any Error>, observation: ToolLoopTraceObservation, context: TurnContext?,
        message: String, sessionId resolvedSession: String, runId: String, turnId boundTurnId: String, replyRowID: String?,
        heardID: String, model: String, reasoningEffort: String, persona: String?, surface: String,
        suppressUserAppend: Bool, chosenPaths: [String], cancelFlagPath: URL?, outputMilestoneGate: TurnLifecycleFirstOutputGate,
        noticeSink: @escaping @Sendable (String, String) async -> Void,
        turn: Turn, work: ChatTurnWork
    ) async -> Result<StructuredChatExecution, any Error> {
        if case .failure(let error) = outcome, error is CancellationError,
           ChatCancelFlag.interruptedForRestart(cancelFlagPath) {
            let event = TurnTraceEvent(turnId: boundTurnId, kind: "turn.interrupted", sessionId: resolvedSession,
                surface: surface, payload: .object(["reason": .string("restart")]), turn: turn)
            do { try await turnTraceBus.deliverDurably(event) }
            catch {
                nativeLog("Turn interruption could not be saved; checkpoint retained: %@", String(describing: error))
                await noticeSink("turn_settlement_failed", "Couldn't save this turn's interruption record.")
            }
            var response = ChatResponse(runId: runId, model: model, reasoningEffort: reasoningEffort,
                output: "", sessionId: resolvedSession, terminalState: .interrupted)
            response.statusDetail = "NativeAgent quit during this turn."
            return .success(StructuredChatExecution(response: response, turn: .failure(error)))
        }
        let stopReadFailure = ChatCancelFlag.readFailure(cancelFlagPath).map(TurnTraceRedactor.redactText)
        let state = StructuredSettlementState(terminal: structuredTerminalEvent(
            outcome, observation: observation, sessionId: resolvedSession, turnId: boundTurnId,
            surface: surface, turn: turn
        ))
        if let stopReadFailure {
            await noticeSink("stop_marker_unreadable", stopReadFailure)
        }
        var settled: Result<StructuredChatExecution, any Error>
        do {
            let execution: StructuredChatExecution
            switch outcome {
            case .success(let produced):
                execution = try await settleProducedChatReply(
                    produced, state: state, message: message, sessionId: resolvedSession, runId: runId,
                    turnId: boundTurnId, heardID: heardID, model: model, reasoningEffort: reasoningEffort,
                    persona: persona, surface: surface, suppressUserAppend: suppressUserAppend,
                    outputMilestoneGate: outputMilestoneGate, stopReadFailure: stopReadFailure,
                    noticeSink: noticeSink, turn: turn, work: work
                )
            case .failure(let error):
                execution = try await settleFailedChatReply(
                    error, state: state, observation: observation, context: context, sessionId: resolvedSession, runId: runId,
                    turnId: boundTurnId, replyRowID: replyRowID, model: model, reasoningEffort: reasoningEffort,
                    persona: persona, surface: surface, chosenPaths: chosenPaths, stopReadFailure: stopReadFailure,
                    noticeSink: noticeSink, turn: turn
                )
            }
            settled = .success(execution)
        } catch {
            if state.terminal.kind != "turn.cancelled" {
                state.terminal = turnFailedEvent(turnId: boundTurnId, sessionId: resolvedSession, surface: surface,
                    error: error, observation: observation, turn: turn)
            }
            nativeLog("Turn reply settlement failed: %@", String(describing: error))
            await noticeSink("turn_settlement_failed", "Couldn't finish saving this turn.")
            settled = .failure(error)
        }
        do {
            let response: ChatResponse?
            switch settled {
            case .success(let execution): response = execution.response
            case .failure: response = nil
            }
            try await settleStructuredTerminal(state.terminal, replySettlement: settled.map { _ in state.savedReply },
                stopReadFailure: stopReadFailure, heardID: heardID, sessionId: resolvedSession, runId: runId,
                turn: turn.with(\.observation, observation), response: response)
        } catch {
            nativeLog("Turn terminal could not be saved; checkpoint retained: %@", String(describing: error))
            await noticeSink("turn_settlement_failed", "Couldn't save this turn's final record.")
            settled = .failure(error)
        }
        if case .success(let execution) = settled, case .success(let produced) = outcome,
           produced.result.cognitiveContextDelivered, execution.response.terminalState == .completed,
           !execution.response.isSilentCompletion {
            await commitRepliedCognitiveTurnProjection(produced.cognitiveProjection)
        }
        if case .success(let produced) = outcome, case .success(let execution) = settled,
           execution.response.terminalState == .completed, let subject = produced.result.quietReflection {
            ContextStageTrace.emitStage(name: .memoryPromotion, elapsedMs: 0, surface: surface,
                labels: ["semanticExtraction": "skipped", "reason": "reflection record stands", "class": subject], turn: turn)
        } else if !state.promotionStarted, turn.afterTurnOrigin != nil {
            var replied = false
            if case .success = outcome, case .success = settled { replied = true }
            let afterReply = await engine.deferMemoryPromotion(userMessage: message, assistantMessage: observation.partialReply,
                toolDispatches: observation.toolDispatches, sessionId: resolvedSession, surface: surface, replied: replied, turn: turn,work: work)
            await afterReply.start()
        }
        return settled
    }

    private final class StructuredSettlementState {
        var terminal: TurnTraceEvent
        var savedReply: String?
        var promotionStarted = false

        init(terminal: TurnTraceEvent) {
            self.terminal = terminal
        }
    }

    private func structuredTerminalEvent(
        _ outcome: Result<ProducedChatTurn, any Error>, observation: ToolLoopTraceObservation,
        sessionId resolvedSession: String, turnId boundTurnId: String, surface: String, turn: Turn
    ) -> TurnTraceEvent {
        var terminal: TurnTraceEvent
        switch outcome {
        case .success(let produced):
            terminal = metacognitiveTerminalEvent(turnId: boundTurnId, sessionId: resolvedSession,
                surface: surface, context: produced.context, result: produced.result, turn: turn)
        case .failure(let error):
            terminal = error is CancellationError
                ? turnCancelledEvent(turnId: boundTurnId, sessionId: resolvedSession, surface: surface,
                                     location: "structured_chat", observation: observation, turn: turn)
                : turnFailedEvent(turnId: boundTurnId, sessionId: resolvedSession, surface: surface,
                                  error: error, observation: observation, turn: turn)
        }
        return terminal
    }

    private func settleProducedChatReply(
        _ produced: ProducedChatTurn, state: StructuredSettlementState, message: String,
        sessionId resolvedSession: String, runId: String, turnId boundTurnId: String, heardID: String,
        model: String, reasoningEffort: String, persona: String?, surface: String, suppressUserAppend: Bool,
        outputMilestoneGate: TurnLifecycleFirstOutputGate, stopReadFailure: String?,
        noticeSink: @escaping @Sendable (String, String) async -> Void, turn: Turn, work: ChatTurnWork
    ) async throws -> StructuredChatExecution {
        let result = produced.result
        let providerCtx = produced.context
        let reply = result.reply
        let transcriptRow = TurnSettle.transcriptRow(for: reply, turn: turn)
        let generatedAttachments = produced.attachments
        var response = ChatResponse(
            runId: runId,
            model: result.modelUsed,
            requestedModel: model.isEmpty ? nil : model,
            reasoningEffort: reasoningEffort.isEmpty ? nil : reasoningEffort,
            output: reply,
            sessionId: resolvedSession,
            personaFingerprint: produced.context?.personaFingerprint,
            contextFingerprint: Self.contextFingerprint(recalledIds: result.recalledIds),
            attachments: generatedAttachments.isEmpty ? nil : generatedAttachments,
            providerCallCount: result.providerCallCount,
            terminalState: result.resolvedTerminalReason(dataRoot: dataRoot).state
        )
        let silence = response.isSilentCompletion ? boundTurnId : nil
        let terminal = state.terminal
        if let silence, case .object(var payload) = terminal.payload {
            response.output = ""
            payload["silence"] = .string(silence)
            state.terminal = TurnTraceEvent(turnId: terminal.turnId, ts: terminal.ts, kind: terminal.kind,
                sessionId: terminal.sessionId, surface: terminal.surface, destinationId: terminal.destinationId,
                threadId: terminal.threadId, payload: .object(payload), turn: nil)
        }
        let answerID = produced.answerID
        if silence == nil {
            try await appendMessage(
                sessionId: resolvedSession,
                role: "assistant",
                content: transcriptRow.text,
                outboundReply: response.output,
                runId: runId,
                attachments: generatedAttachments,
                persona: persona,
                source: ChatThreadKind.transcriptSource(surface: turn.arrivalSurface(authorizing: surface)),
                recalledMemoryIds: result.recalledIds,
                canonicalAssistantCompletion: true,
                outcomeResult: result,
                outcomeContext: providerCtx,
                outcomeTurnID: boundTurnId,
                mechanicalRow: transcriptRow.mechanicalRow,
                requestedResultIntent: TurnSettle.requestedResultIntent(
                    message: message, result: result,
                    sessionID: resolvedSession, runID: runId, surface: surface,
                    resumedRequest: suppressUserAppend && (
                        message.hasPrefix("[NativeAgent internal interaction continuation]") ||
                        message.hasPrefix("[NativeAgent internal approval continuation]")
                    ),
                    turn: turn),
                messageId: answerID,
                turn: turn)
            state.savedReply = transcriptRow.text
            if response.terminalState == .completed, !reply.isEmpty, transcriptRow.mechanicalRow == nil, turn.origin?.authored != .agent {
                BotRunConversation.answered(result.toolDispatches, in: resolvedSession, dataRoot: dataRoot)
            }
        }
        let answerRef = Self.transcriptRef(resolvedSession, answerID)
        let answerState = result.resolvedTerminalReason(dataRoot: dataRoot).state
        await Self.recordAnswer(runID: runId, heardID: heardID, evidence: answerRef, state: answerState,
            dataRoot: dataRoot, words: transcriptRow.text, attachments: generatedAttachments, steeredBy: turn.steeringStamp(),
            conversation: (resolvedSession, boundTurnId), silence: silence, lifeReading: result.lifeReading)
        if let silence {
            guard try Self.silentTurn(dataRoot: dataRoot, sessionId: resolvedSession, runId: runId,
                                     turnId: boundTurnId) == silence else {
                throw ChatOrchestrationError.underlying("The turn's chosen silence could not be saved; repair its experience record.")
            }
        }
        await RepairOwed.settle(dataRoot, operation: "session.delivery:" + resolvedSession + ":" + runId,
                               evidence: silence.map { Experience.Ref(source: "silence", id: $0) } ?? answerRef).value
        if silence == nil, !reply.isEmpty, await outputMilestoneGate.claim() {
            TurnLifecycleTelemetry.emit(
                .surfaceOutputEnqueued,
                surface: surface,
                sessionId: resolvedSession,
                observedBy: "structured_stream.return",
                turnId: boundTurnId,
                on: turnTraceBus,
                turn: turn
            )
        }
        await result.afterReply?.start()
        state.promotionStarted = result.afterReply?.recordsMemory == true
        response.workingCommentaryCharacters = result.workingCommentaryCharacters
        let runtimeExecution = turn.execution
        if response.terminalState != .completed {
            response.runtimeStatus = runtimeExecution?.waitingForApproval == true ? "waiting for approval"
                : runtimeExecution?.waitingForInteraction == true ? "waiting on you" : response.terminalState?.rawValue
        }
        response.statusDetail = runtimeExecution?.waitingForApproval == true ? "Answer the approval card in this conversation."
            : runtimeExecution?.waitingForInteraction == true
                ? (runtimeExecution?.waitingInteraction?.title).map { "\($0) — answer it in the conversation." }
                    ?? "Waiting on your answer in the conversation."
            : turn.tokenBudget?.refusal?.errorDescription
        response.statusDetail = runtimeExecution?.statusDetail(response.statusDetail)
        if let stopReadFailure { response.statusDetail = stopReadFailure }
        response.pendingApprovalID = runtimeExecution?.pendingApprovalID
        if result.terminalReason == .replyCompleted,
           let journal = work.journal,
           await journal.snapshot().runID == runId {
            do {
                try await journal.completeResponse(JSONValue.fromEncodable(response), reply: response.output,
                    peerSources: turn.peerSteering?.checkpointSources ?? [])
            } catch {
                nativeLog("Saved reply; its work journal could not settle: %@", String(describing: error))
                await noticeSink("turn_settlement_failed", "Saved the reply, but couldn't update its work record.")
            }
        }
        self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId,
                         response.runtimeStatus.map { .incomplete(transcriptRow.text, status: $0) }
                             ?? .answered(silence == nil ? transcriptRow.text : ""))
        return StructuredChatExecution(response: response, turn: .success(result))
    }

    private func settleFailedChatReply(
        _ error: any Error, state: StructuredSettlementState, observation: ToolLoopTraceObservation, context: TurnContext?,
        sessionId resolvedSession: String, runId: String, turnId boundTurnId: String, replyRowID: String?,
        model: String, reasoningEffort: String, persona: String?, surface: String, chosenPaths: [String],
        stopReadFailure: String?, noticeSink: @escaping @Sendable (String, String) async -> Void, turn: Turn
    ) async throws -> StructuredChatExecution {
        let cancelled = error is CancellationError
        let observed = observation.partialReply
        let prose = if cancelled, observed.isEmpty, let resumed = turn.resumingCheckpoint,
                       resumed.turnId == boundTurnId, resumed.runId == runId { resumed.keptProse } else { observed }
        let partial = ToolCallParser.visiblePrefix(in: ToolCallParser.stripToolUseMarkers(prose))
        let attachments = ChatGeneratedImageArtifacts.attachments(
            from: observation.toolDispatches, chosen: chosenPaths, dataRoot: dataRoot)
        let saved = try await persistPartialIfNeeded(
            sessionId: resolvedSession, runId: runId, text: partial, attachments: attachments,
            cancelled: cancelled, failure: error, source: ChatThreadKind.transcriptSource(surface: turn.arrivalSurface(authorizing: surface)),
            outcomeContext: context,
            replyRowID: replyRowID, onNotice: noticeSink, turn: turn)
        state.savedReply = saved
        if saved == nil, !cancelled, Self.shouldPersistFailureMessage(surface: surface) {
            try await appendFailureMessageIfNeeded(sessionId: resolvedSession, runId: runId,
                failure: error, persona: persona, surface: surface,
                outcomeContext: context, outcomeTurnID: boundTurnId, turn: turn)
        }
        var response = ChatResponse(runId: runId, model: model, reasoningEffort: reasoningEffort,
            output: saved ?? "", sessionId: resolvedSession, attachments: saved == nil ? nil : attachments)
        response.terminalState = cancelled ? .stopped : .failed
        response.runtimeStatus = response.terminalState?.rawValue
        response.statusDetail = (error as? TurnTokenBudget.Spent)?.errorDescription
            ?? (cancelled ? (saved == nil ? "Stopped." : "Stopped. What was produced has been saved.") : String(describing: error))
        response.statusDetail = turn.execution?.statusDetail(response.statusDetail)
        if let stopReadFailure { response.statusDetail = stopReadFailure }
        self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId,
            cancelled ? .cancelled : .failed(ProviderFailure.report(error)?.userDescription
                ?? (error as? TurnEngineError)?.beforeWork ?? "The reply could not be completed."),
            savedPartial: saved)
        return StructuredChatExecution(response: response, turn: .failure(error))
    }

    func settleUnstartedChatStop(sessionId: String, turn: Turn, stopReadFailure: String?) async throws {
        let terminal = turnCancelledEvent(turnId: turn.id, sessionId: sessionId, surface: "chat", location: "mac_admission", turn: turn)
        try await settleStructuredTerminal(terminal, replySettlement: .success(nil), stopReadFailure: stopReadFailure,
            heardID: turn.id, sessionId: sessionId, runId: turn.run, turn: turn, response: nil)
    }

    private func settleStructuredTerminal(
        _ event: TurnTraceEvent, replySettlement: Result<String?, any Error>, stopReadFailure: String?, heardID: String,
        sessionId resolvedSession: String, runId: String, turn: Turn, response: ChatResponse?
    ) async throws {
        var terminal = event
        if terminal.kind != "turn.terminal" {
            let letGo: ObligationPhase.LetGo = terminal.kind == "turn.cancelled" ? .cancelled : .failed
            await ExperienceStore.record(dataRoot, heardID,
                [.append([.letGo(key: "answer", reason: letGo), .outcome(.init(domain: "turn", status: letGo.rawValue))], to: heardID, open: true)]).value
            await RepairOwed.letGo(dataRoot, operation: "session.delivery:" + resolvedSession + ":" + runId, reason: letGo,
                because: "run \(runId) ended \(letGo.rawValue) with no answer to deliver").value
        }
        if let stopReadFailure, case .object(var payload) = terminal.payload {
            payload["stopMarkerError"] = .string(stopReadFailure)
            terminal = TurnTraceEvent(turnId: terminal.turnId, ts: terminal.ts, kind: terminal.kind,
                sessionId: terminal.sessionId, surface: terminal.surface, destinationId: terminal.destinationId,
                threadId: terminal.threadId, payload: .object(payload), turn: nil)
        }
        try await settleTurnCheckpoint(terminal, sessionId: resolvedSession, runId: runId,
            replySettlement: replySettlement, turn: turn, response: response)
    }

    static func traceFinalToolContract(
        turnId: String,
        wire: [LLMToolSchema],
        surface: String?,
        turn: Turn, work: ChatTurnWork
    ) {
        let ordering = ToolDispatcher.canonicalToolOrder(wire.map(\.name))
        let bytesByName = Dictionary(
            wire.map {
                ($0.name, ToolContractWeight.materialBytes(
                    name: $0.name, description: $0.description,
                    parameterBytes: $0.parametersJSON.count
                ))
            },
            uniquingKeysWith: { a, _ in a }
        )
        let weight = ToolContractWeight.Measurement(
            floorBytes: ordering.floor.reduce(0) { $0 + (bytesByName[$1] ?? 0) },
            appendedBytes: ordering.appended.reduce(0) { $0 + (bytesByName[$1] ?? 0) }
        )
        work.prefixTelemetry?.set(weight)
        var payload: [String: JSONValue] = [
                "tools.finalWireCount": .int(Int64(wire.count)),
                "tools.finalFloorCount": .int(Int64(ordering.floor.count)),
                "tools.finalAppendedCount": .int(Int64(ordering.appended.count)),
                "tools.finalFingerprintSHA256":
                    .string(TurnEngine.toolSchemaFingerprint(wire)),
                "tools.finalNameOrderSHA256": .string(ordering.fingerprintSHA256),
                "tools.finalFloorBytes": .int(Int64(weight.floorBytes)),
                "tools.finalAppendedBytes": .int(Int64(weight.appendedBytes)),
                "tools.finalWireBytes": .int(Int64(weight.wireBytes)),
        ]
        if let share = weight.appendedShareOfWireBytes {
            payload["tools.finalAppendedShareOfWireBytes"] = .double(share)
        }
        TurnTraceBus.fire(TurnTraceEvent(
            turnId: turnId,
            kind: "tools.contract",
            sessionId: turn.session,
            surface: surface,
            payload: .object(payload),
            turn: turn
        ))
    }
}
