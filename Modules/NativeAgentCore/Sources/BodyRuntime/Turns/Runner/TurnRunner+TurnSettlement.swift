import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MindCore
import ProviderRouting
import MacNerves
import NativeAgentShared
// Blueprint: | `TurnRunner+TurnSettlement.swift` | Save the transcript before settling an answer with its question, verify silence and preserve terminal evidence |

extension TurnRunner {
    static func transcriptRef(_ session: String, _ messageID: String) -> Experience.Ref {
        .init(source: DataRootPaths.transcriptSource(session), id: messageID)
    }

    static func face(_ words: String, _ attachments: [MultimodalAttachment], from: String? = nil) -> Experience.Face {
        .init(words: TurnTraceRedactor.redactText(words), artifacts: attachments.compactMap { attachment in
            attachment.path.map { Experience.Ref(source: $0, id: attachment.id) } }, from: from)
    }

    static func recordAnswer(runID: String, heardID: String, evidence: Experience.Ref?, state: TurnEngineResult.TerminalState,
                             dataRoot: URL, words: String, attachments: [MultimodalAttachment], steeredBy: [String]?,
                             conversation: (session: String, turn: String)? = nil, silence: String? = nil) async {
        let id = Experience.answer(run: runID)
        let answerEvidence = silence.map { Experience.Ref(source: "silence", id: $0) } ?? evidence
        var answer = Experience(id: id, kind: .answer, cause: [heardID], evidence: answerEvidence.map { [$0] } ?? [],
            face: silence == nil ? face(words, attachments) : nil,
            addressedTo: silence == nil ? conversation.map { ["conversation:" + $0.session] } ?? [] : [], steeredBy: steeredBy)
        if let conversation, silence == nil {
            answer.evidence.append(.init(source: TurnTracePersistLane.source, id: conversation.turn))
        }
        if silence != nil {
            if let conversation { answer.evidence.append(.init(source: "conversation", id: conversation.session)) }
            answer.outcome = .init(domain: "turn", status: state.rawValue)
        }
        await ExperienceStore.recordAnswer(dataRoot, answer, state: state, conversation: silence == nil ? conversation : nil)
    }

    private static func expansions(_ receipt: JSONValue, tool: String, input: [String: JSONValue]) -> Int {
        let fields = receipt.objectValue ?? [:]
        let scripted = (fields["calls"]?.arrayValue ?? []).count {
            $0.objectValue?["call"]?.stringValue == "context.expand" && $0.objectValue?["status"]?.stringValue == "ok"
        }
        if tool == "app", let receipts = fields["receipts"]?.arrayValue {
            let steps = input["actions"]?.arrayValue ?? []
            return receipts.reduce(scripted) { count, child in
                let sent = ReceiptSteps.request(child.objectValue?["step"], in: steps)
                return count + expansions(child, tool: tool, input: sent ?? [:])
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
        result: TurnEngineResult, terminalReason: TurnEngineResult.TerminalReason,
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
            kind: terminalReason.traceKind,
            sessionId: sessionId,
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
    }

    private func failureReason(_ error: Error) -> TurnEngineResult.TerminalReason {
        let terminalReason: TurnEngineResult.TerminalReason
        if [.authExpired, .codexCLISessionExpired, .routingUnavailable, .modelUnavailable, .noModel].contains(ProviderFailure.classify(error)) {
            terminalReason = .providerRequired
        } else if case .streamInterrupted(let partial, _) = error as? TurnEngineError {
            terminalReason = partial.isEmpty ? .providerFailed : .providerInterrupted
        } else {
            terminalReason = .executionFailed
        }
        return terminalReason
    }

    func turnFailedEvent(
        turnId: String, sessionId: String, surface: String, error: Error, terminalReason: TurnEngineResult.TerminalReason,
        observation: ToolLoopTraceObservation? = nil,
        turn: Turn
    ) -> TurnTraceEvent {
        let reason = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        var payload = observation?.tracePayload ?? [:]
        payload["reason"] = .string(String(reason.prefix(200)))
        payload["status"] = .string(terminalReason.state.rawValue)
        payload["terminalReason"] = .string(terminalReason.rawValue)
        return TurnTraceEvent(
            turnId: turnId,
            kind: terminalReason.traceKind,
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
            turnId: turnId, kind: TurnEngineResult.TerminalReason.cancelled.traceKind, sessionId: sessionId,
            surface: surface, payload: .object(payload),
            turn: turn
        )
    }

    func settleStructuredChatTurn(
        _ outcome: Result<ProducedChatTurn, any Error>, observation: ToolLoopTraceObservation, context: TurnContext?,
        message: String, sessionId resolvedSession: String, runId: String, turnId boundTurnId: String, answerID: String,
        heardID: String, model: String, reasoningEffort: String, persona: String?, surface: String,
        shown: [TurnCheckpoint.ReplyChoice], cancelFlagPath: URL?, outputMilestoneGate: TurnLifecycleFirstOutputGate,
        noticeSink: @escaping @Sendable (String, String) async -> Void,
        turn: Turn, work: ChatTurnWork
    ) async -> Result<StructuredChatExecution, any Error> {
        if case .failure(let error) = outcome, error is CancellationError,
           ChatCancelFlag.interruptedForRestart(cancelFlagPath) {
            await settleLastWord(outputMilestoneGate, reply: nil, sessionId: resolvedSession, turnId: boundTurnId, surface: surface, turn: turn)
            let event = TurnTraceEvent(turnId: boundTurnId, kind: "turn.interrupted", sessionId: resolvedSession,
                surface: surface, payload: .object(["reason": .string("restart")]), turn: turn)
            do { try await turnTraceBus.deliverDurably(event) }
            catch {
                nativeLog("Turn interruption could not be saved: %@", String(describing: error))
                await noticeSink("turn_settlement_failed", "I couldn't save this turn's interruption record." + (DiskRoom.full(error) ? " " + DiskRoom.remedy : ""))
            }
            var response = ChatResponse(runId: runId, model: model, reasoningEffort: reasoningEffort,
                output: "", sessionId: resolvedSession, terminalState: .interrupted)
            response.statusDetail = "NativeAgent quit during this turn."
            return .success(StructuredChatExecution(response: response, turn: .failure(error)))
        }
        let stopReadFailure = ChatCancelFlag.readFailure(cancelFlagPath).map(TurnTraceRedactor.redactText)
        let state = structuredTerminalEvent(
            outcome, observation: observation, sessionId: resolvedSession, turnId: boundTurnId,
            surface: surface, turn: turn
        )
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
                    turnId: boundTurnId, answerID: answerID, heardID: heardID, model: model, reasoningEffort: reasoningEffort,
                    persona: persona, surface: surface,
                    stopReadFailure: stopReadFailure,
                    noticeSink: noticeSink, turn: turn, work: work
                )
            case .failure(let error):
                execution = try await settleFailedChatReply(
                    error, state: state, observation: observation, context: context, sessionId: resolvedSession, runId: runId,
                    turnId: boundTurnId, answerID: answerID, model: model, reasoningEffort: reasoningEffort,
                    persona: persona, surface: surface, shown: shown, stopReadFailure: stopReadFailure,
                    noticeSink: noticeSink, turn: turn
                )
            }
            settled = .success(execution)
        } catch {
            if state.terminal.kind != "turn.cancelled" {
                state.terminal = turnFailedEvent(turnId: boundTurnId, sessionId: resolvedSession, surface: surface,
                    error: error, terminalReason: failureReason(error), observation: observation, turn: turn)
            }
            nativeLog("Turn reply settlement failed: %@", String(describing: error))
            let reason = DiskRoom.full(error) ? DiskRoom.remedy : DiskRoom.shortage(at: dataRoot)
            await noticeSink("turn_settlement_failed", "I couldn't finish saving this turn." + (reason.map { " " + $0 } ?? ""))
            settled = .failure(error)
        }
        let reply: String? = switch (outcome, settled) {
        case (.success, .success(let execution)): execution.response.output
        default: nil
        }
        await settleLastWord(outputMilestoneGate, reply: reply, sessionId: resolvedSession, turnId: boundTurnId, surface: surface, turn: turn)
        await turn[SettledDocuments.self]?.settle(sessionID: resolvedSession, dataRoot: dataRoot)
        do {
            let response: ChatResponse?
            switch settled {
            case .success(let execution): response = execution.response
            case .failure: response = nil
            }
            try await settleStructuredTerminal(state.terminal, replySettlement: settled.map { _ in state.savedReply },
                stopReadFailure: stopReadFailure, heardID: state.answerSubmitted ? nil : heardID, sessionId: resolvedSession, runId: runId,
                turn: turn.with(\.observation, observation), response: response)
        } catch {
            nativeLog("Turn terminal could not be saved: %@", String(describing: error))
            let full = DiskRoom.full(error)
            let alreadyTold = if case .failure(let first) = settled { full && DiskRoom.full(first) } else { false }
            if !alreadyTold {
                await noticeSink("turn_settlement_failed", "I couldn't save this turn's final record." + (full ? " " + DiskRoom.remedy : ""))
            }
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
        if AgentJob.isID(resolvedSession) {
            await AgentJobs.lineMoved(resolvedSession, run: runId, to: try? settled.get().response,
                sources: turn.peerSteering?.checkpointSources ?? [], dataRoot: dataRoot)
        }
        return settled
    }

    private func settleLastWord(_ gate: TurnLifecycleFirstOutputGate, reply: String?, sessionId: String, turnId: String, surface: String,
                                turn: Turn) async {
        guard let last = await gate.settle(reply: reply) else { return }
        let observedBy = last.streamed ? "structured_stream.progress" : "structured_stream.return"
        for milestone in (last.first ? [.surfaceOutputEnqueued, .surfaceLastWord] : [.surfaceLastWord]) as [TurnLifecycleMilestone] {
            TurnLifecycleTelemetry.emit(milestone, surface: surface, sessionId: sessionId, observedBy: observedBy, at: last.at,
                turnId: turnId, on: turnTraceBus, turn: turn)
        }
    }

    private final class StructuredSettlementState {
        var terminal: TurnTraceEvent
        var savedReply: String?
        var answerSubmitted = false
        var promotionStarted = false

        let reason: TurnEngineResult.TerminalReason
        init(terminal: TurnTraceEvent, reason: TurnEngineResult.TerminalReason) {
            self.reason = reason
            self.terminal = terminal
        }
    }

    private func structuredTerminalEvent(
        _ outcome: Result<ProducedChatTurn, any Error>, observation: ToolLoopTraceObservation,
        sessionId resolvedSession: String, turnId boundTurnId: String, surface: String, turn: Turn
    ) -> StructuredSettlementState {
        let reason: TurnEngineResult.TerminalReason
        let terminal: TurnTraceEvent
        switch outcome {
        case .success(let produced):
            reason = produced.result.resolvedTerminalReason(dataRoot: dataRoot)
            terminal = metacognitiveTerminalEvent(turnId: boundTurnId, sessionId: resolvedSession,
                surface: surface, context: produced.context, result: produced.result, terminalReason: reason, turn: turn)
        case .failure(let error):
            reason = error is CancellationError ? .cancelled : failureReason(error)
            terminal = error is CancellationError
                ? turnCancelledEvent(turnId: boundTurnId, sessionId: resolvedSession, surface: surface,
                                     location: "structured_chat", observation: observation, turn: turn)
                : turnFailedEvent(turnId: boundTurnId, sessionId: resolvedSession, surface: surface,
                                  error: error, terminalReason: reason, observation: observation, turn: turn)
        }
        return StructuredSettlementState(terminal: terminal, reason: reason)
    }

    private func settleProducedChatReply(
        _ produced: ProducedChatTurn, state: StructuredSettlementState, message: String,
        sessionId resolvedSession: String, runId: String, turnId boundTurnId: String, answerID: String, heardID: String,
        model: String, reasoningEffort: String, persona: String?, surface: String,
        stopReadFailure: String?,
        noticeSink: @escaping @Sendable (String, String) async -> Void, turn: Turn, work: ChatTurnWork
    ) async throws -> StructuredChatExecution {
        let result = produced.result
        let providerCtx = produced.context
        let reply = result.reply
        let transcriptRow = TurnSettle.transcriptRow(for: reply, turn: turn)
        let generatedAttachments = produced.attachments
        let answerState = state.reason.state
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
            terminalState: answerState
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
                outcomeResult: result, terminalReason: state.reason,
                outcomeContext: providerCtx,
                outcomeTurnID: boundTurnId,
                mechanicalRow: transcriptRow.mechanicalRow,
                requestedResultIntent: TurnSettle.requestedResultIntent(
                    message: message, result: result,
                    sessionID: resolvedSession, runID: runId, surface: surface,
                    turn: turn),
                messageId: answerID,
                turn: turn)
            state.savedReply = transcriptRow.text
            if response.terminalState == .completed, !reply.isEmpty, transcriptRow.mechanicalRow == nil, turn.origin?.authored != .agent {
                BotRunConversation.answered(result.toolDispatches, in: resolvedSession, dataRoot: dataRoot)
            }
        }
        let answerRef = Self.transcriptRef(resolvedSession, answerID)
        await Self.recordAnswer(runID: runId, heardID: heardID, evidence: answerRef, state: answerState,
            dataRoot: dataRoot, words: transcriptRow.text, attachments: generatedAttachments, steeredBy: turn.steeringStamp(),
            conversation: (resolvedSession, boundTurnId), silence: silence)
        state.answerSubmitted = true
        if let silence {
            guard try Self.silentTurn(dataRoot: dataRoot, sessionId: resolvedSession, runId: runId,
                                     turnId: boundTurnId) == silence else {
                throw ChatOrchestrationError.underlying("The turn's chosen silence could not be saved; repair its experience record.")
            }
        }
        await result.afterReply?.start()
        state.promotionStarted = result.afterReply?.recordsMemory == true
        response.workingCommentaryCharacters = result.workingCommentaryCharacters
        let runtimeExecution = turn.execution
        if response.terminalState != .completed {
            response.runtimeStatus = runtimeExecution?.waitingForApproval == true ? "waiting for approval"
                : runtimeExecution?.waitingForInteraction == true ? "waiting on you" : response.terminalState?.rawValue
        }
        if runtimeExecution?.waitingForApproval == true {
            response.statusDetail = "Answer the approval card in this conversation."
        } else if runtimeExecution?.waitingForInteraction == true {
            response.statusDetail = (runtimeExecution?.waitingInteraction?.title).map { "\($0) — answer it in the conversation." }
                ?? "Waiting on your answer in the conversation."
        } else {
            response.statusDetail = turn.tokenBudget?.refusal?.errorDescription ?? result.providerFailure
        }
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
                await noticeSink("turn_settlement_failed", "I saved the reply but couldn't update its work record." + (DiskRoom.full(error) ? " " + DiskRoom.remedy : ""))
            }
        }
        self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, answer: answerID,
                         response.runtimeStatus.map { .incomplete(transcriptRow.text, status: $0) }
                             ?? .answered(silence == nil ? transcriptRow.text : ""))
        return StructuredChatExecution(response: response, turn: .success(result))
    }

    private func settleFailedChatReply(
        _ error: any Error, state: StructuredSettlementState, observation: ToolLoopTraceObservation, context: TurnContext?,
        sessionId resolvedSession: String, runId: String, turnId boundTurnId: String, answerID: String,
        model: String, reasoningEffort: String, persona: String?, surface: String, shown: [TurnCheckpoint.ReplyChoice],
        stopReadFailure: String?, noticeSink: @escaping @Sendable (String, String) async -> Void, turn: Turn
    ) async throws -> StructuredChatExecution {
        let cancelled = error is CancellationError
        let observed = observation.partialReply
        let prose = if cancelled, observed.isEmpty, let resumed = turn.resumingCheckpoint,
                       resumed.turnId == boundTurnId, resumed.runId == runId { resumed.keptProse } else { observed }
        let partial = ToolCallParser.visiblePrefix(in: ToolCallParser.stripToolUseMarkers(prose))
        let attachments = ChatGeneratedImageArtifacts.attachments(shown)
        let saved = try await persistPartialIfNeeded(
            sessionId: resolvedSession, runId: runId, text: partial, attachments: attachments,
            cancelled: cancelled, failure: error, terminalReason: state.reason, source: ChatThreadKind.transcriptSource(surface: turn.arrivalSurface(authorizing: surface)),
            outcomeContext: context,
            replyRowID: answerID, onNotice: noticeSink, turn: turn)
        state.savedReply = saved
        if saved == nil, !cancelled, Self.shouldPersistFailureMessage(surface: surface) {
            try await appendFailureMessageIfNeeded(sessionId: resolvedSession, runId: runId,
                failure: error, terminalReason: state.reason, persona: persona, surface: surface,
                outcomeContext: context, outcomeTurnID: boundTurnId, turn: turn)
        }
        var response = ChatResponse(runId: runId, model: model, reasoningEffort: reasoningEffort,
            output: saved ?? "", sessionId: resolvedSession, attachments: saved == nil ? nil : attachments)
        response.terminalState = state.reason.state
        response.runtimeStatus = response.terminalState?.rawValue
        response.statusDetail = (error as? TurnTokenBudget.Spent)?.errorDescription
            ?? (cancelled ? (saved == nil ? "Stopped." : "Stopped. What was produced has been saved.") : String(describing: error))
        response.statusDetail = turn.execution?.statusDetail(response.statusDetail)
        if let stopReadFailure { response.statusDetail = stopReadFailure }
        self.liveTurns?.emit(sessionId: resolvedSession, surface: surface, runId: runId, answer: answerID,
            cancelled ? .cancelled : .failed(ProviderFailure.report(error)?.userDescription
                ?? (error as? TurnEngineError)?.beforeWork ?? "The reply could not be completed."))
        return StructuredChatExecution(response: response, turn: .failure(error))
    }

    func settleUnstartedChatStop(sessionId: String, turn: Turn, stopReadFailure: String?) async throws {
        let terminal = turnCancelledEvent(turnId: turn.id, sessionId: sessionId, surface: "chat", location: "mac_admission", turn: turn)
        let delivery: Result<String?, any Error>
        do {
            try await MessageDelivery.take(turn, in: sessionId)
            delivery = .success(nil)
        } catch { delivery = .failure(error) }
        try await settleStructuredTerminal(terminal, replySettlement: delivery, stopReadFailure: stopReadFailure,
            heardID: turn.id, sessionId: sessionId, runId: turn.run, turn: turn, response: nil)
        _ = try delivery.get()
    }

    private func settleStructuredTerminal(
        _ event: TurnTraceEvent, replySettlement: Result<String?, any Error>, stopReadFailure: String?, heardID: String?,
        sessionId resolvedSession: String, runId: String, turn: Turn, response: ChatResponse?
    ) async throws {
        var terminal = event
        if let heardID, terminal.kind != "turn.terminal" {
            let letGo: ObligationPhase.LetGo = terminal.kind == "turn.cancelled" ? .cancelled : .failed
            await ExperienceStore.record(dataRoot, heardID,
                [.append([.letGo(key: "answer", reason: letGo), .outcome(.init(domain: "turn", status: letGo.rawValue))], to: heardID, open: true)]).value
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
