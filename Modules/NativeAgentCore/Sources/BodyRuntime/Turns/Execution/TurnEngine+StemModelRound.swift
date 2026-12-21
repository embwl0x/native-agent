import SenseCore
import MacNerves
import MindCore
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import Synchronization
import NativeAgentShared
// Blueprint: | `TurnEngine+StemModelRound.swift` | Open, stream and settle a model round with one checkpointed correction for an oversized draft |

extension TurnEngine {
    static func paragraphJoined(_ base: String, _ next: String) -> String {
        guard let last = base.last, !last.isNewline, let first = next.first, !first.isNewline else { return base + next }
        return base + "\n\n" + next
    }

    func modelRound(_ stem: TurnStem, _ effect: [String: JSONValue], closeClass: String?) async throws {
        if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) { throw stem.stopCarryingPartial() }
        if stem.voice.replyTextSettled {
            stem.voice.replyTextSettled = false
            await stem.progress?(.replyTextSettled(false))
        }
        let round = ModelRound(roundBaseVisibleText: stem.voice.visibleText)
        round.closeClass = closeClass
        round.spokeAndLanded = effect["purpose"] == .string("tool_round") && stem.voice.visibleText.dropFirst(stem.voice.arrivalMark).contains(where: { !$0.isWhitespace })
            && !stem.tally.previousRoundFailed
            && stem.turn.execution?.waitingForApproval != true && stem.turn.execution?.waitingInteraction == nil
        stem.voice.liveBreakOwed = true
        stem.voice.liveInAuthoredReply = false

        do {
            try await runModelRound(stem, round, effect)
        } catch {
            await recordCloseOutcome(stem, round)
            throw error
        }
        await recordCloseOutcome(stem, round)
    }

    private func runModelRound(_ stem: TurnStem, _ round: ModelRound, _ effect: [String: JSONValue]) async throws {
        do { try await stem.providerAdmission?() }
        catch is CancellationError { throw stem.stopCarryingPartial() }
        do {
            let wire = try await prepareRequest(stem, round)
            try await streamRound(stem, round, effect, wire: wire)
        } catch {
            guard try await roundFailed(stem, round, error) else { return }
        }
        try await settleRound(stem, round)
    }

    private func recordCloseOutcome(_ stem: TurnStem, _ round: ModelRound) async {
        guard let subject = round.closeClass, let root = stem.dataRoot else { return }
        let spoken = round.iterEmittedProse.contains { !$0.isWhitespace }
        guard let outcome = round.closeOutcome ?? (spoken ? .yielded : nil) else { return }
        let turnID = stem.turn.id
        await ExperienceStore.record(root, turnID) { store in
            let row = try outcome.encoded()
            try await store.note([.init(source: "mind", at: Date(), subject: subject,
                kind: "close", row: row, once: "close|" + turnID)], durable: true)
        }.value
    }

    private func keepPartial(_ stem: TurnStem, _ round: ModelRound) async -> String {
        var kept: String
        if round.arrivalCut {
            let tail = round.visibleTail(stem.toolCallCodec)
            kept = round.iterEmittedProse + String(tail.dropLast(ToolCallCodec.markerPrefixTailLength(tail)))
        } else {
            kept = round.toolBoundaryReason == .fabricatedResult
                ? round.iterEmittedProse : round.visiblePartial(stem.toolCallCodec)
        }
        if round.arrivalCut, let last = kept.last(where: { !$0.isWhitespace }), !".!?…:".contains(last) {
            kept = String(kept[..<(kept.lastIndex { !$0.isWhitespace }.map { kept.index(after: $0) } ?? kept.endIndex)]) + "…"
        }
        if kept.hasPrefix(round.iterEmittedProse) {
            let tail = String(kept.dropFirst(round.iterEmittedProse.count))
            if !tail.isEmpty {
                await live(stem, tail)
                round.iterEmittedProse += tail
            }
        }
        stem.voice.visibleText = Self.paragraphJoined(round.roundBaseVisibleText, kept)
        stem.voice.retainProse(kept, commentary: round.arrivalCut)
        round.streamedCalls.removeAll(keepingCapacity: true)
        round.pendingProtocolDelta.removeAll(keepingCapacity: true)
        return kept
    }

    private func admittingReminders(in messages: [LLMMessage], stem: TurnStem, round: ModelRound? = nil) -> [LLMMessage] {
        guard !stem.owed.reminders.isEmpty else { return messages }
        let allowed = ambientRecallAllowed(stem.turn, sessionId: stem.sessionId, surface: stem.surface)
        var admitted = messages
        var calls: Set<String> = []
        for (index, original) in stem.wire.conversation.enumerated() {
            guard original.role == .user else { calls.removeAll(); continue }
            for case .toolResult(let id, _, _) in original.content { calls.insert(id) }
            var content = messages[index].content
            for reminder in stem.owed.reminders where calls.contains(reminder.callID) {
                guard let block = content.firstIndex(of: .text(reminder.text)) else { continue }
                if allowed { round?.deliveredReminders.append(reminder) }
                else { content.remove(at: block) }
            }
            if content.count != messages[index].content.count {
                admitted[index] = LLMMessage(role: .user, content: content)
            }
        }
        return allowed ? admitted : admitted.filter { $0.role != .user || !$0.content.isEmpty }
    }

    private static func roundCall(_ stem: TurnStem) -> LLMCall {
        stem.call.with(\.turn, stem.turn).with(\.session, stem.sessionId)
            .with(\.cacheScope, stem.wire.resolvedTurnContext.historyReplaySpec?.strand?.key)
    }

    private func prepareRequest(_ stem: TurnStem, _ round: ModelRound) async throws -> [LLMMessage] {
        if stem.tally.providerCallCount > 0, let sessionId = stem.sessionId, !sessionId.isEmpty, let root = remPinsDataRoot, let cursor = stem.owed.agentNow {
            let at = Date()
            let audience = try Self.elsewhereAudience(root: root, sessionID: sessionId, turn: stem.turn)
            if audience != .neither {
                let breath = await ChatWorkspaceBinding.breath(turn: stem.turn, dataRoot: root, scope: sessionId,
                    peer: audience == .restrictedPeer, since: cursor.at, shown: stem.owed.breathActs,
                    lineage: stem.wire.resolvedTurnContext.historyReplaySpec?.strand?.units ?? [], at: at)
                if let text = breath.text, breath.read || text != stem.owed.lastBreath {
                    Self.appendStructuredUserNudge(text, to: &stem.wire.conversation)
                    stem.owed.lastBreath = text
                    stem.owed.breathActs.formUnion(breath.acts)
                }
                if breath.read { round.elsewhere = AgentNowCursor(at: at, text: breath.text) }
            }
        }
        if !(try await readArrivals(stem)).isEmpty { round.closeClass = nil; round.spokeAndLanded = false }
        stem.wire.conversation = admittingReminders(in: stem.wire.conversation, stem: stem)
        if stem.sessionId != nil, !(stem.work.prefixTelemetry?.marksRequestShapeUnmeasured == true) {
            let additional = try ConversationPrefixSeeding.additionalMessages(in: stem.wire.conversation, after: stem.wire.prefixSeed)
            if let fit = stem.work.fit {
                await stem.wire.bookkeeping.value
                let encoded = try stem.toolCallCodec.providerMessages(
                    additional, records: stem.tally.dispatches, schemas: stem.wire.ctx.toolSchemas, turn: stem.turn)
                let fitted = try await fit(stem.wire.resolvedTurnContext, stem.toolCallCodec, encoded, stem.turnWindowTokens)
                let changed = fitted.historyContextWindow != stem.wire.resolvedTurnContext.historyContextWindow
                stem.wire.resolvedTurnContext = fitted
                if changed {
                    try stem.wire.reseed(keeping: additional, afterToolRound: stem.tally.counters.toolRoundCount > 0, turn: stem.turn,
                        codec: stem.toolCallCodec, prefixSink: stem.prefixSink, surface: stem.surface, sessionId: stem.sessionId,
                        runId: stem.runId, replacementUserMessageID: stem.replacementUserMessageID, dataRoot: stem.dataRoot)
                }
            }
        }
        stem.wire.startBookkeeping()
        let fittedWire: [LLMMessage]
        do {
            guard let root = remPinsDataRoot else {
                throw ProviderRoutingError.configurationFailed("The turn's request measurement owner is unavailable.")
            }
            let owner = stem.sessionId ?? stem.runId ?? stem.turn.id
            let fitted = try await ModelRoundKernel.fitAndMeasure(stem.wire.conversation, codec: stem.toolCallCodec,
                records: stem.tally.dispatches, context: stem.wire.ctx, system: stem.wire.wireSystem.prompt,
                tools: stem.toolCallCodec.requestTools(stem.wire.providerTools.schemas), window: stem.turnWindowTokens,
                root: root, surface: stem.surface, session: stem.sessionId, owner: owner, turn: stem.turn,
                call: Self.roundCall(stem))
            round.reasoningCharacters = fitted.reasoningCharacters
            stem.wire.conversation = fitted.conversation
            round.associationPageReceipts = stem.wire.resolvedTurnContext.fluidContextTurn?
                .associationPageReceipts(in: fitted.conversation) ?? []
            fittedWire = fitted.wire
        }
        if stem.tally.providerCallCount == 0 {
            let snapshotRequest = try ConversationPrefixSeeding.Request(seed: stem.wire.prefixSeed,
                system: stem.wire.wireSystem.prompt, segments: stem.wire.wireSystem.segments,
                tools: stem.toolCallCodec.requestTools(stem.wire.providerTools.schemas))
            let publication = remPinsDataRoot.flatMap { root in
                stem.sessionId.map { ContextFedRecord.begin(sessionId: $0, dataRoot: root) }
            }
            let prefixSink = stem.prefixSink, surface = stem.surface, sessionId = stem.sessionId, runId = stem.runId, turn = stem.turn
            let preceding = stem.wire.bookkeeping
            stem.wire.bookkeeping = Task {
                await preceding.value
                await Self.recordWireSnapshot(request: snapshotRequest, messages: fittedWire,
                    publication: publication, prefix: prefixSink?.current,
                    surface: surface, sessionId: sessionId, runId: runId, turn: turn)
            }
        }
        try await capture(stem, turn: stem.turn, work: stem.work)
        stem.tally.providerCallCount += 1
        stem.tally.counters.providerRoundCount += 1
        if stem.tally.previousRoundFailed { stem.tally.counters.roundsAfterToolFailureCount += 1 }
        stem.tally.previousRoundFailed = false
        return fittedWire
    }

    private func streamRound(_ stem: TurnStem, _ round: ModelRound, _ effect: [String: JSONValue], wire: [LLMMessage]) async throws {
        let providerRoute = stem.wire.ctx.providerId ?? stem.turn.admission?.provider
        let serviceTier = stem.wire.ctx.serviceTier ?? stem.turn.admission?.serviceTier
        let purpose: String
        if stem.call.purpose == "other", case .string(let named)? = effect["purpose"] { purpose = named }
        else { purpose = stem.call.purpose }
        let events = round.providerEvents
        let captureEvents: @Sendable (SSEEvent) -> Void = { event in
            guard providerRoute == "anthropic_oauth_direct" else { return }
            events.raw.withLock { raw in
                if let name = event.event { raw += "event: \(name)\n" }
                raw += "data: " + event.data.replacingOccurrences(of: "\n", with: "\ndata: ") + "\n\n"
            }
        }
        let consumeStream: (Turn, LLMCall) async throws -> Void = { [self] turn, call in
            try await ProviderStreamContext.$diagnosticEvent.withValue(captureEvents) {
            try await holding(call.with(\.lifetime.dispatched, stem.requestDispatched)) { call in
            try await holding(call.with(\.purpose, purpose)) { call in
            let arrivals = if let sessionId = stem.sessionId {
                await ChatTurnSteering.shared.arrivals(sessionId: sessionId)
            } else { AsyncStream<ChatTurnSteering.Offer> { $0.finish() } }
            let admitted = admittingReminders(in: wire, stem: stem, round: round)
            if let words = round.elsewhere?.text,
               !admitted.reversed().prefix(while: { $0.role == .user }).contains(where: { $0.content.contains(.text(words)) }) {
                round.elsewhere = nil
            }
            round.workShown = stem.turn[AgentScreen.WorkDelivery.self]?.shown(in: admitted, calls: Set(stem.tally.dispatches.compactMap(\.id))) ?? []
            round.arrivalCut = try await ModelRoundKernel.streamRound(llm: stem.llm,
                messages: admitted, system: stem.wire.wireSystem.prompt,
                model: stem.wire.ctx.modelId, schemas: stem.wire.providerTools.schemas,
                call: call.with(\.turn, turn), codec: stem.toolCallCodec, round: round, stop: stem.cancelFlagPath,
                hearing: (arrivals, { offer in
                    guard let sessionId = stem.sessionId,
                          await ChatTurnSteering.shared.canHear(offer, sessionId: sessionId, run: turn.run),
                          try await stem.part.hear(offer, turn: stem.turn) else { return false }
                    return await ChatTurnSteering.shared.canHear(offer, sessionId: sessionId, run: turn.run)
                })) { event, safe in
                switch event {
                case .toolBoundary(let reason):
                    round.toolBoundaryReason = reason
                case .replyTextSettled(let settled):
                    if settled {
                        let prose = round.tailAtDispatch(stem.toolCallCodec)
                        if !prose.isEmpty {
                            round.iterEmittedProse += prose
                            await live(stem, prose)
                        }
                        round.pendingProtocolDelta.removeAll(keepingCapacity: true)
                    }
                    stem.voice.replyTextSettled = settled
                    await stem.progress?(.replyTextSettled(settled))
                case .textDelta(let delta):
                    if !delta.isEmpty {
                        round.emitted = true
                        try await commitDelivery(stem, round: round)
                        if !stem.voice.emittedProviderFirstDelta {
                            stem.voice.emittedProviderFirstDelta = true
                            TurnLifecycleTelemetry.emit(
                                .providerFirstDelta, surface: stem.surface, sessionId: stem.sessionId,
                                observedBy: "structured_tool_loop.stream", turn: turn)
                        }
                    }
                    if round.iterAccumulated.utf8.count == delta.utf8.count { stem.voice.visibleText = Self.paragraphJoined(round.roundBaseVisibleText, delta) }
                    else { stem.voice.visibleText += delta }
                    if !safe.isEmpty {
                        round.iterEmittedProse += safe
                        await live(stem, safe)
                        await moved(stem, nil, words: true, turn: turn)
                    } else if !delta.isEmpty {
                        let due = stem.voice.lastMovement.map { ContinuousClock.now - $0 >= .seconds(1) } ?? true
                        let written = due ? ToolCallParser.callBeingWritten(in: round.pendingProtocolDelta) : nil
                        await moved(stem, written.map { LLMStreamCallInput(name: $0.name, input: $0.input.utf8) }, turn: turn)
                    }
                case .toolCall(let call):
                    round.emitted = true
                    try await commitDelivery(stem, round: round)
                    await moved(stem, nil, turn: turn)
                    guard let parsed = try stem.toolCallCodec.decode(call) else { return }
                    round.streamedCalls.append(parsed)
                case .keepAlive:
                    await moved(stem, nil, turn: turn)
                case .callInput(let input):
                    await moved(stem, input, turn: turn)
                }
            }
            }
            }
            }
        }
        var requestCall = Self.roundCall(stem)
        let requestTurn = stem.turn.admitting(model: .some(stem.wire.ctx.modelId), provider: .some(providerRoute),
            reasoningEffort: .some(stem.wire.ctx.reasoningEffort), serviceTier: .some(serviceTier))
        requestCall.allowsSilentCompletion = round.allowsSilence(requestCall)
        requestCall.turn = requestTurn
        let seed = try stem.wire.prefixSeed
        requestCall.currentUserIndex = seed.currentUserIndex
        requestCall.sealedMessageCount = SessionHistoryMessages.sealedCount(seed.context)
        requestCall.systemSegments = stem.wire.wireSystem.segments
        requestCall.withinTurnReuse = true
        requestCall.prefixMeasurement = stem.work.prefixTelemetry
        requestCall.recordsSessionUsage = requestCall.conversationRequest && !requestCall.requestShapeUnmeasured
            && (stem.turn.rows.hiddenInput == nil || stem.replacementUserMessageID != nil)
            && stem.runId != nil && stem.sessionId != nil
        if requestCall.recordsSessionUsage { try seed.requireReplay() }
        let progress = stem.progress
        requestCall.lifetime.status = { kind, text in
            await progress?(.notice(kind: kind, text: text))
        }
        requestCall.inspectorThinkingSummarized = InspectorThinkingLane.isEnabledForSurface(stem.surface)
        requestCall.spent = stem.tally.spent
        try await consumeStream(requestTurn, requestCall)
    }

    private func roundFailed(_ stem: TurnStem, _ round: ModelRound, _ error: Error) async throws -> Bool {
        if let failure = error as? ChatTurnSteering.Unconfirmed { throw failure }
        if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) || error is CancellationError {
            if ChatCancelFlag.interruptedForRestart(stem.cancelFlagPath) { _ = await keepPartial(stem, round) }
            throw stem.stopCarryingPartial()
        }
        if let draft = error as? ModelRoundKernel.DraftLimit {
            round.iterAccumulated = round.iterEmittedProse
            let kept = await keepPartial(stem, round)
            await stem.progress?(.writing(nil))
            if TurnObservation.correctedDraft(in: stem.part.log) {
                throw ToolFailureError(draft.localizedDescription, effects: .none, owner: "Model round", code: "tool_draft_limit")
            }
            await stem.progress?(.notice(kind: "tool_draft_limit", text: "Stopped an oversized draft before it ran. Continuing from completed work."))
            try await observe(stem, .draftLimit(bytes: draft.received), kept: kept)
            try await capture(stem, turn: stem.turn, work: stem.work)
            return false
        }
        if let spent = error as? TurnTokenBudget.Spent {
            _ = await keepPartial(stem, round)
            try await budgetSpent(stem, reason: spent, emitted: round.emitted, turn: stem.turn)
            return false
        }
        if let failure = error as? ToolFailureError,
           failure.code == "context_window_exceeded" {
            throw failure
        }
        if stem.sessionId != nil, !(stem.work.prefixTelemetry?.marksRequestShapeUnmeasured == true),
           ProviderRecoveryPolicy.isContextOverflow(error) {
            let detail = stem.wire.ctx.providerId == "deepseek" ? ProviderFailure.diagnosticDescription(error) : error.localizedDescription
            throw ToolFailureError("""
                The provider refused this request's context window after fitting: \(detail). Retained history was not \
                truncated. Repair the model-window/token measurement or reduce the current input before continuing.
                """,
                effects: .none, owner: stem.wire.ctx.modelId, code: "context_window_exceeded", status: .refused, recovery: .repair)
        }
        let cause = ProviderFailure.classify(error)
        if cause == .malformedResponse || cause == .emptyCompletion {
            let raw = round.providerEvents.raw.withLock { $0 }
            if !raw.isEmpty {
                ProviderOutputDiagnostics.writeDiagnostic(raw, reason: cause == .emptyCompletion ? "empty_completion" : "malformed_stream",
                    dataRoot: remPinsDataRoot, call: stem.call)
            }
        }
        stem.tally.counters.failedProviderAttemptCount += 1
        if round.iterAccumulated.isEmpty, case .outputLengthLimit(let partial) = error as? LLMError {
            round.iterAccumulated = partial
        }
        if error is ProviderRecovery.Stopped,
           try stem.toolCallCodec.roundCalls(streamed: round.streamedCalls, text: round.iterAccumulated, schemas: stem.wire.ctx.toolSchemas,
               recordShims: false, turn: stem.turn).isEmpty {
            _ = await keepPartial(stem, round)
            throw TurnEngineError.streamInterrupted(partial: stem.voice.visibleText, underlying: error)
        }
        if ProviderRecoveryPolicy.isRecoverable(error),
           try !stem.toolCallCodec.roundCalls(streamed: round.streamedCalls, text: round.iterAccumulated, schemas: stem.wire.ctx.toolSchemas, recordShims: false, turn: stem.turn)
               .isEmpty
            || !round.visiblePartial(stem.toolCallCodec).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            round.toolBoundaryReason = .interrupted
            return true
        }
        let kept = await keepPartial(stem, round)
        if ProviderRecoveryPolicy.isContextOverflow(error) {
            try await providerFailed(stem, error, emitted: round.emitted, turn: stem.turn)
        } else if case .outputLengthLimit = error as? LLMError {
            try await observe(stem, .lengthLimit(chars: kept.count), kept: kept)
        } else {
            try await providerFailed(stem, error, emitted: round.emitted, turn: stem.turn)
        }
        return false
    }

    private func settleRound(_ stem: TurnStem, _ round: ModelRound) async throws {
        if round.arrivalCut {
            let kept = await keepPartial(stem, round)
            stem.wire.keep(prose: kept)
            try await capture(stem, turn: stem.turn, work: stem.work)
            let read = !(try await readArrivals(stem)).isEmpty
            try await observe(stem, .cut(arrivalRead: read, kept: kept.count))
            try await capture(stem, turn: stem.turn, work: stem.work)
            TurnTraceBus.fireFromContext(kind: "provider.roundCut", surface: stem.surface, payload: .object([
                "round": .int(Int64(stem.tally.providerCallCount)), "proseCharacters": .int(Int64(kept.count)),
                "arrivalRead": .bool(read), "effects": .string("none"),
            ]), turn: stem.turn)
            return
        }
        stem.tally.providerFailurePending = stem.call.providerRecovery?.stopped != nil
        let iterProse = ToolCallParser.stripProtocolDebris(round.iterAccumulated)
        let markup = round.streamedCalls.isEmpty && round.toolBoundaryReason == nil
            ? try stem.toolCallCodec.nativeMarkupCalls(in: round.iterAccumulated, schemas: stem.wire.ctx.toolSchemas, turn: stem.turn)
            : nil
        func saveSuspiciousReply() {
            let visible = iterProse.trimmingCharacters(in: .whitespacesAndNewlines)
            guard visible.split(whereSeparator: { $0.isWhitespace }).count < 2
                || (visible.count < 12 && iterProse.contains(where: { "<=>".contains($0) })) else { return }
            let raw = round.providerEvents.raw.withLock { $0 }
            if !raw.isEmpty { ProviderOutputDiagnostics.writeDiagnostic(raw, reason: "suspicious_reply", dataRoot: remPinsDataRoot, call: stem.call) }
        }
        let markerCodec = stem.toolCallCodec == .textMarkers
            ? TextMarkerCodec(schemas: stem.wire.ctx.toolSchemas,
                turnActiveTools: stem.turn.offeredTools ?? [], catalogNames: Set(stem.wire.ctx.toolsAvailable), turn: stem.turn)
            : nil
        func resolvesTextCall(_ name: String) throws -> Bool {
            guard round.streamedCalls.isEmpty, round.toolBoundaryReason == nil else { return false }
            if name == "app" { return true }
            return try AppActions.action(name, dataRoot: stem.turn.dataRoot, turn: stem.turn) != nil
        }
        let violation: ToolCallProtocolViolation?
        if let markup {
            violation = markup.violation
        } else if let markerCodec {
            violation = try markerCodec.malformedCall(in: round.iterAccumulated, resolvesTextCall: resolvesTextCall)
        } else {
            violation = try ToolCallParser.formattedToolCallViolation(in: iterProse,
                toolNames: Set(stem.wire.ctx.toolsAvailable), resolvesTextCall: resolvesTextCall)
        }
        let allowsSilence = round.allowsSilence(stem.call)
        let bare = iterProse.split(whereSeparator: \.isWhitespace)
        let placeholderOnly = !bare.isEmpty && bare.allSatisfy { $0.hasPrefix("_") || $0.hasPrefix("<") && $0.hasSuffix(">") }
        let written = try markerCodec?.calls(in: round.iterAccumulated, recordShims: false) ?? []
        let rawEmpty = !round.iterAccumulated.contains(where: { !$0.isWhitespace })
        let debrisOnly = !rawEmpty && !iterProse.contains(where: { !$0.isWhitespace })
        if round.toolBoundaryReason == nil, markup == nil, violation == nil, written.isEmpty, round.streamedCalls.isEmpty,
           placeholderOnly || debrisOnly || (rawEmpty && !allowsSilence) {
            saveSuspiciousReply()
            stem.voice.visibleText = round.roundBaseVisibleText
            if placeholderOnly || debrisOnly {
                round.closeClass = nil
                stem.tally.counters.protocolViolationRoundCount += 1
                stem.tally.counters.protocolViolationStreak += 1
                if stem.tally.counters.protocolViolationStreak == 1 {
                    try await observe(stem, .malformedCall(why: placeholderOnly
                        ? "the reply wrote a placeholder where its call belongs, so nothing ran"
                        : "the reply held only tool-call markup with no readable call or words, so nothing ran"), kept: "")
                } else {
                    try await providerFailed(stem, ProviderFailure.Diagnostic(cause: .malformedResponse,
                        detail: "The model wrote malformed text where its answer or call belongs again after a format correction."),
                        emitted: round.emitted, turn: stem.turn)
                }
                return
            }
            try await providerFailed(stem, ProviderFailure.Diagnostic(cause: .emptyCompletion,
                detail: "The provider completed without an answer or a tool call."), emitted: round.emitted, turn: stem.turn)
            return
        }
        if allowsSilence, round.streamedCalls.isEmpty, !iterProse.contains(where: { !$0.isWhitespace }) {
            try await commitDelivery(stem, round: round)
        }
        if let violation {
            stem.tally.counters.protocolViolationRoundCount += 1
            stem.tally.counters.protocolViolationStreak += 1
            let rejectedBytes = Data(round.iterAccumulated.utf8)
            var diagnostic: [String: JSONValue] = [
                "type": .string(violation.traceType),
                "byteSize": .int(Int64(rejectedBytes.count)),
                "sha256": .string(SHA256Hex.of(rejectedBytes)),
            ]
            do {
                if let file = try ProviderOutputDiagnostics.writeDiagnostic(round.iterAccumulated, reason: violation.traceType,
                    dataRoot: remPinsDataRoot, call: stem.call)
                    .get() {
                    diagnostic["path"] = .string(file.path)
                }
            } catch { diagnostic["file_error"] = .string(error.localizedDescription) }
            TurnTraceBus.fireFromContext(kind: "tool.protocol_violation", surface: stem.surface, payload: .object(diagnostic), turn: stem.turn)
            let kept: String
            if violation.isTextOnlyCall {
                stem.voice.visibleText = round.roundBaseVisibleText
                kept = ""
            } else {
                kept = await keepPartial(stem, round)
            }
            if stem.tally.counters.protocolViolationStreak == 1 {
                try await observe(stem, .malformedCall(why: violation.modelFeedback), kept: kept)
            } else {
                try await providerFailed(stem, ProviderFailure.Diagnostic(cause: .malformedResponse,
                    detail: "The model repeated malformed tool-call text after a format correction."), emitted: round.emitted, turn: stem.turn)
            }
            return
        }
        let providerCalls = try markup?.calls ?? stem.toolCallCodec.roundCalls(
            streamed: round.streamedCalls, text: round.iterAccumulated, schemas: stem.wire.ctx.toolSchemas, turn: stem.turn)
        stem.tally.counters.protocolViolationStreak = 0
        let roundTail = providerCalls.isEmpty
            ? round.visibleTail(stem.toolCallCodec)
            : (round.toolBoundaryReason == .fabricatedResult ? "" : round.tailAtDispatch(stem.toolCallCodec))
        let roundProse = (round.iterEmittedProse + roundTail).trimmingCharacters(in: .whitespacesAndNewlines)
        TurnTraceBus.fireFromContext(kind: "provider.roundOutput", surface: stem.surface, payload: .object([
            "round": .int(Int64(stem.tally.providerCallCount)),
            "proseCharacters": .int(Int64(roundProse.count)),
            "toolCallCount": .int(Int64(providerCalls.count)),
        ]), turn: stem.turn)
        if !providerCalls.isEmpty || !roundProse.isEmpty { round.closeOutcome = .yielded }
        else if round.toolBoundaryReason == nil, rawEmpty { round.closeOutcome = .empty }
        if providerCalls.isEmpty {
            saveSuspiciousReply()
            if let toolBoundaryReason = round.toolBoundaryReason {
                let kept = await keepPartial(stem, round)
                try await observe(stem, .boundary(toolBoundaryReason), kept: kept)
                return
            }
            if !round.pendingProtocolDelta.isEmpty {
                await live(stem, round.visibleTail(stem.toolCallCodec))
            }
            stem.wire.keep(prose: iterProse)
            if !(try await readArrivals(stem)).isEmpty {
                stem.voice.retainProse(iterProse)
                try await observe(stem, .arrival)
                return
            }
            var event: [String: JSONValue] = ["type": .string("model"), "text": .string(iterProse), "calls": .array([])]
            event["reflect"] = await reflectionReading(stem, closing: iterProse)
            try await stem.part.deliver([.object(event)], turn: stem.turn)
            return
        }

        let pendingProse = round.toolBoundaryReason == .fabricatedResult
            ? "" : round.tailAtDispatch(stem.toolCallCodec)
        if !pendingProse.isEmpty {
            round.iterEmittedProse += pendingProse
            await live(stem, pendingProse)
        }
        let emitted = ToolCallParser.stripProtocolDebris(round.iterEmittedProse)
        let said = emitted.split(whereSeparator: \.isWhitespace)
        let speech = !said.isEmpty && said.allSatisfy { $0.hasPrefix("_") }
            || !emitted.contains(where: { $0.isLetter || $0.isNumber }) ? "" : emitted
        stem.voice.visibleText = Self.paragraphJoined(round.roundBaseVisibleText, speech)
        stem.voice.retainProse(speech, commentary: true)
        if let sessionId = stem.sessionId, ChatTurnSteering.hasPersonWaiting(sessionId) {
            let offers = try await readArrivals(stem, keeping: round.iterEmittedProse)
            if !offers.isEmpty {
                let arrival = offers.first(where: \.blocksUnstarted)?.arrivalKind ?? .message
                stem.tally.round = nil
                try await observe(stem, .arrival, unstarted: (providerCalls, arrival))
                return
            }
        }
        stem.tally.round = (providerCalls, stem.toolCallCodec == .textMarkers ? round.iterAccumulated : round.iterEmittedProse, markerCodec, round.toolBoundaryReason)
        let made = providerCalls.map { JSONValue.object(["name": .string($0.name), "input": .object($0.input)]) }
        stem.tally.repeated = made == stem.tally.repeated.calls ? (made, stem.tally.repeated.call, stem.tally.repeated.count + 1) : (made, providerCalls.map { call in
            if case .string(let action)? = call.input["action"] { action } else { call.name }
        }.joined(separator: ", "), 1)
        if stem.tally.repeated.count > stem.tally.longest.count { stem.tally.longest = (stem.tally.repeated.call, stem.tally.repeated.count) }
        try await stem.part.deliver([.object(["type": .string("model"), "text": .string(round.iterEmittedProse),
            "calls": .array(providerCalls.enumerated().map {
                .object(["index": .int(Int64($0.offset)), "id": .string($0.element.id), "name": .string($0.element.name),
                         "input": .object($0.element.input)])
            })])], turn: stem.turn)
    }

    func moved(_ stem: TurnStem, _ input: LLMStreamCallInput?, words: Bool = false, turn: Turn) async {
        let now = ContinuousClock.now
        if let last = stem.voice.lastMovement, now - last < .seconds(1) { return }
        stem.voice.lastMovement = now
        let writing = input.map(TurnCallWriting.init(streaming:))
        var tick: [String: JSONValue] = [:]
        if let writing { tick = ["call": .string(writing.call), "bytes": .int(Int64(writing.bytes))] }
        TurnTraceBus.fireFromContext(kind: "stream.tick", payload: .object(tick), turn: turn)
        if !words { await stem.progress?(.writing(writing)) }
    }
}
