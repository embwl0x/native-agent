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
// Blueprint: | `TurnEngine+StemModelRound.swift` | Open, stream and settle a model round. Hold routed prose until the round knows what stands. Checkpoint one correction for an oversized draft |

extension TurnEngine {
    static func paragraphJoined(_ base: String, _ next: String) -> String {
        guard let last = base.last, !last.isNewline, let first = next.first, !first.isNewline else { return base + next }
        return base + "\n\n" + next
    }

    func modelRound(_ stem: TurnStem, purpose: String?) async throws {
        if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) { throw stem.stopCarryingPartial() }
        if stem.voice.replyTextSettled {
            stem.voice.replyTextSettled = false
            await stem.progress?(.replyTextSettled(false))
        }
        if purpose == "tool_round", try await readArrivals(stem).isEmpty, try await workIsSettled(stem) {
            var event: [String: JSONValue] = ["type": .string("model"), "text": .string(""), "calls": .array([])]
            event["reflect"] = await reflectionReading(stem, closing: "")
            try await stem.part.deliver([.object(event)], turn: stem.turn)
            return
        }
        let round = ModelRound(roundBaseVisibleText: stem.voice.visibleText)
        round.answered = purpose == "tool_round" && stem.answered
            && !stem.tally.previousRoundFailed
            && stem.turn.execution?.waitingForApproval != true && stem.turn.execution?.waitingInteraction == nil
        round.workBehind = Self.hasWorkBehind(stem)
        stem.voice.liveBreakOwed = true
        stem.voice.liveInAuthoredReply = false

        do { try await stem.providerAdmission?() }
        catch is CancellationError { throw stem.stopCarryingPartial() }
        do {
            let wire = try await prepareRequest(stem, round)
            stem.wire.warm = nil
            try await streamRound(stem, round, purpose: purpose, wire: wire)
            stem.wire.warm = round.warm
        } catch {
            guard try await roundFailed(stem, round, error) else { return }
        }
        try await settleRound(stem, round)
    }

    private func keepPartial(_ stem: TurnStem, _ round: ModelRound, interrupted: Bool = false) async -> String {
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
                if !stem.routed { await live(stem, tail) }
                round.iterEmittedProse += tail
            }
        }
        if stem.routed { await live(stem, kept) }
        stem.voice.visibleText = Self.paragraphJoined(round.roundBaseVisibleText, kept)
        stem.retainProse(kept, commentary: interrupted || round.arrivalCut || round.toolBoundaryReason == .interrupted)
        round.streamedCalls.removeAll(keepingCapacity: true)
        round.pendingProtocolDelta.removeAll(keepingCapacity: true)
        return kept
    }

    private func admittingReminders(in messages: [LLMMessage], stem: TurnStem, round: ModelRound? = nil) -> [LLMMessage] {
        guard !stem.owed.reminders.isEmpty else { return messages }
        let allowed = ambientRecallAllowed(stem.turn, sessionId: stem.sessionId, surface: stem.surface)
        var admitted = messages
        var calls: Set<String> = [], hidden: Set<String> = []
        for (index, original) in stem.wire.conversation.enumerated() {
            guard original.role == .user else { calls.removeAll(); hidden.removeAll(); continue }
            for case .toolResult(let id, let text, _) in original.content {
                calls.insert(id)
                if ResultReading.pointerOnly(text) { hidden.insert(id) }
            }
            var content = messages[index].content
            for reminder in stem.owed.reminders where calls.contains(reminder.callID) {
                guard let block = content.firstIndex(of: .text(reminder.text)) else { continue }
                if allowed, hidden.isDisjoint(with: reminder.reads) { round?.deliveredReminders.append(reminder) }
                else { content.remove(at: block) }
            }
            if content.count != messages[index].content.count {
                admitted[index] = LLMMessage(role: .user, content: content)
            }
        }
        return admitted.filter { $0.role != .user || !$0.content.isEmpty }
    }

    static func roundCall(_ stem: TurnStem) -> LLMCall {
        stem.call.with(\.turn, stem.turn).with(\.session, stem.sessionId)
            .with(\.cacheScope, stem.wire.resolvedTurnContext.historyReplaySpec?.strand?.key)
    }

    func broughtToOpening(_ stem: TurnStem) async throws -> String? {
        var changed: String?
        if let ground = stem.ground {
            stem.ground = nil
            changed = try await Self.untilStopped(stem.cancelFlagPath) {
                await withTaskCancellationHandler { await ground.value } onCancel: { ground.cancel() }
            }
        }
        let news: String? = if let looks = stem.looks { try await Self.untilStopped(stem.cancelFlagPath, { await looks.ready() }) } else { nil }
        return [stem.wire.restart, news, stem.turn.untrustedSteering ? nil : changed].compactMap { $0 }.joined(separator: "\n\n").trimmedNonEmpty
    }

    private func prepareRequest(_ stem: TurnStem, _ round: ModelRound) async throws -> [LLMMessage] {
        try await momentsSettledMeanwhile(stem)
        if stem.tally.providerCallCount > 0, let looks = stem.looks,
           let news = try await Self.untilStopped(stem.cancelFlagPath, { await looks.ready() }) {
            Self.appendStructuredUserNudge(news, to: &stem.wire.conversation)
        }
        if !(try await readArrivals(stem)).isEmpty { round.answered = false; round.workBehind = false }
        stem.wire.conversation = admittingReminders(in: stem.wire.conversation, stem: stem)
        var prepared: SessionRequestFit.Fitted?
        if stem.sessionId != nil, !(stem.work.prefixTelemetry?.marksRequestShapeUnmeasured == true) {
            if let fit = stem.work.fit {
                await stem.wire.bookkeeping.value
                let codec = stem.toolCallCodec, records = stem.tally.dispatches
                let additional = try ConversationPrefixSeeding.additionalMessages(in: stem.wire.conversation, after: stem.wire.prefixSeed)
                let fitted = try await fit(stem.wire.resolvedTurnContext, codec, .init(additional: additional, records: records, warm: stem.wire.warm) {
                    try codec.providerMessages($0, records: records)
                }, stem.turnWindowTokens)
                let changed = fitted.context.historyContextWindow != stem.wire.resolvedTurnContext.historyContextWindow
                stem.wire.resolvedTurnContext = fitted.context
                prepared = fitted
                if changed {
                    stem.wire.reseed(fitted.request, messages: fitted.conversation,
                        afterToolRound: stem.tally.counters.toolRoundCount > 0, turn: stem.turn,
                        prefixSink: stem.prefixSink, surface: stem.surface, sessionId: stem.sessionId,
                        runId: stem.runId, replacementUserMessageID: stem.replacementUserMessageID, dataRoot: stem.dataRoot)
                } else { stem.wire.conversation = fitted.conversation }
            }
        }
        stem.wire.startBookkeeping()
        let fittedWire: [LLMMessage]
        do {
            guard let root = remPinsDataRoot else {
                throw ProviderRoutingError.configurationFailed("The turn's request measurement owner is unavailable.")
            }
            let owner = stem.sessionId ?? stem.runId ?? stem.turn.id
            let fitted = try await ModelRoundKernel.fitAndMeasure(stem.wire.pictures, prepared: prepared, codec: stem.toolCallCodec,
                records: stem.tally.dispatches, context: stem.wire.ctx, system: stem.wire.wireSystem.prompt,
                tools: stem.toolCallCodec.requestTools(stem.wire.providerTools.schemas), window: stem.turnWindowTokens,
                root: root, surface: stem.surface, session: stem.sessionId, owner: owner, turn: stem.turn,
                call: Self.roundCall(stem))
            stem.wire.settle(fitted.pictures, surface: stem.surface, sessionID: stem.sessionId, turn: stem.turn)
            round.expansionPageReceipts = stem.wire.resolvedTurnContext.fluidContextTurn?
                .expansionPageReceipts(in: fitted.wire) ?? []
            fittedWire = fitted.wire
            stem.wire.imageRound = fitted.pictures.round(turn: stem.turn, window: stem.turnWindowTokens, size: fitted.size)
            round.measured = (fitted.size.requestCharacters, fitted.size.pictureTokens)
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
        try await capture(stem)
        stem.tally.providerCallCount += 1
        stem.tally.counters.providerRoundCount += 1
        if stem.tally.previousRoundFailed { stem.tally.counters.roundsAfterToolFailureCount += 1 }
        stem.tally.previousRoundFailed = false
        return fittedWire
    }

    private func streamRound(_ stem: TurnStem, _ round: ModelRound, purpose: String?, wire: [LLMMessage]) async throws {
        let providerRoute = stem.wire.ctx.providerId ?? stem.turn.admission?.provider
        let purpose = stem.call.purpose == "other" ? purpose ?? "other" : stem.call.purpose
        let events = round.providerEvents
        let streamProse = !stem.routed
        let captureEvents: @Sendable (SSEEvent) -> Void = { event in
            guard providerRoute == "anthropic_oauth_direct" else { return }
            let data = event.data
            guard !["\"thinking\":", "thinking_delta", "signature_delta", "redacted_thinking"].contains(where: data.contains) else { return }
            events.raw.withLock { raw in
                if let name = event.event { raw += "event: \(name)\n" }
                raw += "data: " + data.replacingOccurrences(of: "\n", with: "\ndata: ") + "\n\n"
            }
        }
        let opened = stem.requestDispatched, hold = stem.wire.resolvedTurnContext.historyReplaySpec?.hold
        let surface = stem.surface, sessionID = stem.sessionId, sender = stem.turn
        let conversation = OpenedSelf.conversation(stem.wire.resolvedTurnContext, session: sessionID, turn: sender), opening = stem.wire.opening
        let dispatched: @Sendable () -> Void = {
            opened()
            if let opening { OpenedSelf.sent(opening, in: conversation) }
            hold?.sent(sessionID: sessionID, surface: surface, turn: sender)
        }
        let consumeStream: (Turn, LLMCall) async throws -> Void = { [self] turn, call in
            try await ProviderStreamContext.$diagnosticEvent.withValue(captureEvents) {
            try await holding(call.with(\.lifetime.dispatched, dispatched)) { call in
            try await holding(call.with(\.purpose, purpose)) { call in
            let arrivals = if let sessionId = stem.sessionId {
                await ChatTurnSteering.shared.arrivals(sessionId: sessionId)
            } else { AsyncStream<ChatTurnSteering.Offer> { $0.finish() } }
            let admitted = admittingReminders(in: wire, stem: stem, round: round)
            let fitted = stem.toolCallCodec == .textMarkers ? stem.wire.conversation : admitted
            ResultReading.retainWholeLooks(&stem.tally.dispatches, in: fitted)
            round.readings = ResultReading.offered(stem.tally.dispatches.dropFirst(stem.owed.resultsDelivered), in: fitted)
            round.sheetsShown = stem.turn.execution?.sheetsShown(in: admitted) ?? []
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
                            if streamProse { await live(stem, prose) }
                        }
                        round.pendingProtocolDelta.removeAll(keepingCapacity: true)
                    }
                    stem.voice.replyTextSettled = settled
                    await stem.progress?(.replyTextSettled(settled))
                case .textDelta(let delta):
                    if !delta.isEmpty {
                        round.emitted = true
                        if !stem.voice.emittedProviderFirstDelta {
                            stem.voice.emittedProviderFirstDelta = true
                            TurnLifecycleTelemetry.emit(
                                .providerFirstDelta, surface: stem.surface, sessionId: stem.sessionId,
                                observedBy: "structured_tool_loop.stream", turn: turn)
                        }
                        try await commitDelivery(stem, round: round)
                    }
                    if round.iterAccumulated.utf8.count == delta.utf8.count { stem.voice.visibleText = Self.paragraphJoined(round.roundBaseVisibleText, delta) }
                    else { stem.voice.visibleText += delta }
                    if !safe.isEmpty {
                        round.iterEmittedProse += safe
                        if streamProse { await live(stem, safe) }
                        await moved(stem, nil, words: true, turn: turn)
                    } else if !delta.isEmpty, stem.voice.movementIsDue() {
                        let written = ToolCallParser.callBeingWritten(in: round.pendingProtocolDelta)
                        await moved(stem, written.map { LLMStreamCallInput(name: $0.name, input: $0.input.utf8) }, turn: turn)
                    }
                case .toolCall(let call):
                    round.emitted = true
                    try await commitDelivery(stem, round: round)
                    await moved(stem, nil, turn: turn)
                    guard let parsed = try stem.toolCallCodec.decode(call) else { return }
                    round.streamedCalls.append(parsed)
                case .keepAlive:
                    await moved(stem, nil, alive: true, turn: turn)
                case .callInput(let input):
                    await moved(stem, input, turn: turn)
                case .reasoning: break
                case .reasoningRefused:
                    stem.wire.conversation = stem.wire.conversation.map(\.withoutReasoning)
                }
            }
            }
            }
            }
        }
        var requestCall = Self.roundCall(stem)
        requestCall[ConversationWire.self] = stem.wire.attempts
        let requestTurn = stem.turn
        requestCall.allowsSilentCompletion = round.allowsSilence(requestCall) || stem.tally.hasToolWork
        let seed = try stem.wire.prefixSeed
        requestCall.currentUserIndex = seed.currentUserIndex
        requestCall.developerAfterUser = seed.delivery == .developerAfterUser
        requestCall.sealedMessageCount = SessionHistoryMessages.sealedCount(seed.context)
        requestCall.systemSegments = stem.wire.wireSystem.segments
        requestCall.withinTurnReuse = true
        requestCall.measured = round.measured
        requestCall.prefixMeasurement = stem.work.prefixTelemetry
        requestCall.recordsSessionUsage = requestCall.conversationRequest && !requestCall.requestShapeUnmeasured
            && (stem.turn.rows.hiddenInput == nil || stem.replacementUserMessageID != nil || WorkConversation.handle(stem.sessionId) != nil)
            && stem.runId != nil && stem.sessionId != nil
        if requestCall.recordsSessionUsage { try seed.requireReplay() }
        let progress = stem.progress
        requestCall.lifetime.status = { kind, text in
            await progress?(.notice(kind: kind, text: text))
        }
        requestCall.lifetime.asking = {
            TurnTraceBus.fireFromContext(kind: "stream.tick", payload: .object(["thinking": .bool(true)]), turn: requestTurn)
            await progress?(.thinking)
        }
        requestCall.spent = stem.tally.spent
        try await consumeStream(requestTurn, requestCall)
    }

    private func roundFailed(_ stem: TurnStem, _ round: ModelRound, _ error: Error) async throws -> Bool {
        if let failure = error as? ChatTurnSteering.Unconfirmed { throw failure }
        if error is ProviderHold.Moved {
            _ = await keepPartial(stem, round, interrupted: true)
            await stem.work.checkpoint?.capture(prose: stem.voice.retainedProse,
                commentaryCharacters: stem.voice.workingCommentaryCharacters, log: stem.part.log, turn: stem.turn)
            throw error
        }
        if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) || error is CancellationError {
            if ChatCancelFlag.interruptedForRestart(stem.cancelFlagPath) {
                _ = await keepPartial(stem, round, interrupted: true)
            }
            throw stem.stopCarryingPartial()
        }
        if let draft = error as? ModelRoundKernel.DraftLimit {
            round.iterAccumulated = round.iterEmittedProse
            let kept = await keepPartial(stem, round)
            if TurnObservation.correctedDraft(in: stem.part.log) {
                throw ToolFailureError(draft.localizedDescription, effects: .none, owner: "Model round", code: "tool_draft_limit")
            }
            await stem.progress?(.notice(kind: "tool_draft_limit", text: "Stopped an oversized draft before it ran. Continuing from completed work."))
            try await observe(stem, .draftLimit(bytes: draft.received), kept: kept)
            try await capture(stem)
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
            throw ToolFailureError(ProviderFailure.contextTooLong.localizedDescription,
                effects: .none, owner: stem.wire.ctx.modelId, code: "context_window_exceeded", status: .refused,
                instruction: ProviderFailure.diagnosticDescription(error), recovery: .repair)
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
        if stem.call.providerRecovery?.asksAgain == true {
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
        if let held = stem.turn[HeldNote.self]?.take() { Self.appendStructuredUserNudge(held, to: &stem.wire.conversation) }
        if round.arrivalCut {
            let kept = await keepPartial(stem, round)
            stem.wire.keep(prose: kept)
            try await capture(stem)
            let read = !(try await readArrivals(stem)).isEmpty
            try await observe(stem, .cut(arrivalRead: read, kept: kept.count))
            try await capture(stem)
            TurnTraceBus.fireFromContext(kind: "provider.roundCut", surface: stem.surface, payload: .object([
                "round": .int(Int64(stem.tally.providerCallCount)), "proseCharacters": .int(Int64(kept.count)),
                "arrivalRead": .bool(read), "effects": .string("none"),
            ]), turn: stem.turn)
            return
        }
        stem.tally.providerFailure = nil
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
            try await correctEmptyReply(stem, round, placeholderOnly: placeholderOnly, debrisOnly: debrisOnly)
            return
        }
        if allowsSilence, round.streamedCalls.isEmpty, !iterProse.contains(where: { !$0.isWhitespace }) {
            try await commitDelivery(stem, round: round)
        }
        if let violation {
            try await correctViolation(violation, stem, round)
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
        if providerCalls.isEmpty {
            saveSuspiciousReply()
            if let toolBoundaryReason = round.toolBoundaryReason {
                let kept = await keepPartial(stem, round)
                try await observe(stem, .boundary(toolBoundaryReason), kept: kept)
                return
            }
            if !stem.routed, !round.pendingProtocolDelta.isEmpty {
                await live(stem, roundTail)
            }
            stem.wire.keep(prose: iterProse, thoughts: round.spokenThoughts)
            let arrivals = try await readArrivals(stem, retaining: iterProse)
            if arrivals.isEmpty, stem.routed, !roundProse.isEmpty || stem.turn.replyChoices?.selections(for: stem.turn).isEmpty == false,
               try await crossedReturn(stem, withdrawingTo: round.roundBaseVisibleText) {
                try await observe(stem, .crossedAnswer)
                return
            }
            if stem.routed { await live(stem, iterProse) }
            if !arrivals.isEmpty {
                try await observe(stem, .arrival)
                return
            }
            var event: [String: JSONValue] = ["type": .string("model"), "text": .string(iterProse), "calls": .array([])]
            event["reflect"] = await reflectionReading(stem, closing: iterProse)
            try await stem.part.deliver([.object(event)], turn: stem.turn)
            return
        }

        try await acceptProposals(providerCalls, tail: roundTail, thoughts: markup == nil ? round.spokenThoughts : round.spokenThoughts.opening,
                                  markerCodec: markerCodec, stem, round)
    }

    private func correctEmptyReply(_ stem: TurnStem, _ round: ModelRound, placeholderOnly: Bool, debrisOnly: Bool) async throws {
        stem.voice.visibleText = round.roundBaseVisibleText
        if placeholderOnly || debrisOnly {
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
        if stem.tally.hasToolWork, !stem.voice.answerAsked {
            stem.voice.awaitAnswer(asked: true)
            try await observe(stem, .unanswered)
            return
        }
        try await providerFailed(stem, ProviderFailure.Diagnostic(cause: .emptyCompletion,
            detail: "The provider completed without an answer or a tool call."), emitted: round.emitted, turn: stem.turn)
    }

    private func correctViolation(_ violation: ToolCallProtocolViolation, _ stem: TurnStem, _ round: ModelRound) async throws {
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
        let kept: String, refused = round.toolBoundaryReason == .refusal
        if violation.isTextOnlyCall {
            stem.voice.visibleText = round.roundBaseVisibleText
            kept = ""
        } else {
            kept = await keepPartial(stem, round)
        }
        if stem.tally.counters.protocolViolationStreak == 1 {
            try await observe(stem, refused ? .boundary(.refusal) : .malformedCall(why: violation.modelFeedback), kept: kept)
        } else {
            try await providerFailed(stem, ProviderFailure.Diagnostic(cause: refused ? .refused : .malformedResponse,
                detail: refused ? "The provider's safety layer refused the reply again."
                    : "The model repeated malformed tool-call text after a format correction."), emitted: round.emitted, turn: stem.turn)
        }
    }

    private func acceptProposals(_ providerCalls: [ParsedToolCall], tail roundTail: String, thoughts: RoundThoughts,
                                 markerCodec: TextMarkerCodec?, _ stem: TurnStem, _ round: ModelRound) async throws {
        if !roundTail.isEmpty {
            round.iterEmittedProse += roundTail
            if !stem.routed { await live(stem, roundTail) }
        }
        let emitted = ToolCallParser.stripProtocolDebris(round.iterEmittedProse)
        let said = emitted.split(whereSeparator: \.isWhitespace)
        let speech = !said.isEmpty && said.allSatisfy { $0.hasPrefix("_") }
            || !emitted.contains(where: { $0.isLetter || $0.isNumber }) ? "" : emitted
        if stem.routed { await live(stem, speech) }
        stem.voice.visibleText = Self.paragraphJoined(round.roundBaseVisibleText, speech)
        stem.retainProse(speech, commentary: true)
        if !speech.isEmpty { await stem.progress?(.proseKept(stem.voice.retainedProse)) }
        if let sessionId = stem.sessionId, ChatTurnSteering.hasPersonWaiting(sessionId) {
            let offers = try await readArrivals(stem, keeping: round.iterEmittedProse)
            if !offers.isEmpty {
                let arrival = offers.first(where: \.blocksUnstarted)?.arrivalKind ?? .message
                stem.tally.round = nil
                try await observe(stem, .arrival, unstarted: (providerCalls, arrival))
                return
            }
        }
        stem.tally.round = (stem.part.log.count, providerCalls, stem.toolCallCodec == .textMarkers ? round.iterAccumulated : round.iterEmittedProse, markerCodec,
                            round.toolBoundaryReason, thoughts)
        let made = providerCalls.map { JSONValue.object(["name": .string($0.name), "input": .object($0.input)]) }
        stem.tally.repeated = made == stem.tally.repeated.calls ? (made, stem.tally.repeated.call, stem.tally.repeated.count + 1) : (made, providerCalls.map { call in
            if case .string(let action)? = call.input["action"] { action } else { call.name }
        }.joined(separator: ", "), 1)
        if stem.tally.repeated.count > stem.tally.longest.count { stem.tally.longest = (stem.tally.repeated.call, stem.tally.repeated.count) }
        let met = await meetAct(stem, providerCalls)
        try await stem.part.deliver([.object(["type": .string("model"), "text": .string(round.iterEmittedProse),
            "calls": .array(providerCalls.enumerated().map {
                .object(["index": .int(Int64($0.offset)), "id": .string($0.element.id), "name": .string($0.element.name),
                         "input": .object($0.element.input)])
            })])], met: met, turn: stem.turn)
    }

    func moved(_ stem: TurnStem, _ input: LLMStreamCallInput?, words: Bool = false, alive: Bool = false, turn: Turn) async {
        guard stem.voice.movementIsDue(alive: alive) else { return }
        stem.voice.lastMovement = (ContinuousClock.now, alive)
        let writing = input.map(TurnCallWriting.init(streaming:))
        var tick: [String: JSONValue] = words ? ["words": .bool(true)] : [:]
        if let writing { tick = ["call": .string(writing.call), "bytes": .int(Int64(writing.bytes))] }
        TurnTraceBus.fireFromContext(kind: "stream.tick", payload: .object(tick), turn: turn)
        if !words { await stem.progress?(.writing(writing)) }
    }
}
