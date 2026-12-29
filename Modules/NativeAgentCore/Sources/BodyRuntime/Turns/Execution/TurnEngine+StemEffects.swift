import Dispatch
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
// Blueprint: | `TurnEngine+StemEffects.swift` | `TurnEngine`: `drive` (the stem's loop: runs the agent's turn part's effects, hands it each event with each result's declared effect (and, when every call of a round has a `say` that stands, their words as `say`), logs at every host-call boundary; the agent's own `app` calls run once as their own dispatch round through the same door and gates, and a turn may act or end before any model call; the turn returns at `reply.end` and `after`, and nothing of the agent's runs after it); a `provider_failure` event carries the failure's code, work state and whether repair is owed, and an empty completion is counted as its event is recorded. A draft correction carries its size across restart |

extension TurnEngine {
    func drive(_ stem: TurnStem) async throws -> TurnEngineResult? {
        while true {
            if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) {
                throw stem.stopCarryingPartial()
            }
            if stem.part.replied { return try await finishReply(stem) }
            guard let effect = try await stem.part.next(turn: stem.turn, current: stem.tally.round) else { return nil }
            switch effect {
            case .stream(let text):
                if !text.isEmpty {
                    if !stem.voice.liveInAuthoredReply { stem.voice.liveBreakOwed = true }
                    stem.voice.liveInAuthoredReply = true
                    await live(stem, text)
                    stem.voice.visibleText += text
                    stem.part.sent(text)
                }
                try await capture(stem)
                continue
            case .notebook(let set):
                if let root = remPinsDataRoot {
                    try await AttentionNotebook.write(set, dataRoot: root, turn: stem.turn.id, version: stem.part.version, trial: stem.part.trialID)
                }
                try await capture(stem)
                continue
            case .app(let call):
                stem.turn[ChatTurnSteering.Speech.self]?.leave()
                try await runAppEffects(stem, call)
                continue
            case .model(let purpose, let note):
                stem.turn[ChatTurnSteering.Speech.self]?.leave()
                defer { stem.wire.startBookkeeping() }
                try await prepareModelCall(stem, note: note)
                try await modelRound(stem, purpose: purpose)
            case .end, .after:
                try await capture(stem)
                continue
            }
        }
    }

    private func finishReply(_ stem: TurnStem) async throws -> TurnEngineResult {
        await stem.wire.bookkeeping.value
        if stem.tally.providerCallCount == 0 { try await commitDelivery(stem) }
        let quietReturn = stem.quietReturn
        let reply = quietReturn ? "" : Self.joinedProse(stem.voice.retainedProse, stem.part.answered)
        let waiting = stem.turn.execution.map { $0.waitingInteraction != nil || $0.waitingForApproval } ?? false
        let after = !stem.work.thinking && (stem.tally.providerFailure != nil || stem.part.afterTurn)
        let quietClass = after || stem.work.thinking ? nil : stem.part.quietReflection
        if after || quietClass != nil {
            await queueStoppedRuns(dispatches: stem.tally.dispatches, surface: stem.surface, turn: stem.turn)
        }
        let replyContext: TurnContext
        if !stem.wire.cortexPrepared, let reading = stem.part.context.reading {
            replyContext = try reading.get().context
        } else {
            replyContext = stem.wire.ctx
        }
        let completed = await finishReplyTurn(
            reply: waiting ? ChatTurnExecution.waitingReply(visible: reply, turn: stem.turn) : reply,
            ctx: replyContext, dispatches: stem.tally.dispatches, startNs: stem.startNs,
            providerCallCount: stem.tally.providerCallCount,
            userMessage: stem.userMessage, sessionId: stem.sessionId, surface: stem.surface,
            workingCommentaryCharacters: quietReturn || stem.voice.workingCommentaryCharacters == 0 ? nil : stem.voice.workingCommentaryCharacters,
            completionState: stem.tally.providerFailure != nil || waiting ? .incomplete : .completed,
            afterTurn: after,
            took: stem.tally.counters.toolRoundCount == 0 ? nil : Self.took(rounds: stem.tally.counters.providerRoundCount, tokens: stem.tally.spent.withLock { $0.total },
                seconds: Int((DispatchTime.now().uptimeNanoseconds &- stem.startNs) / 1_000_000_000), repeated: stem.tally.longest),
            shown: stem.part.shown, turn: stem.turn, work: stem.work)
        var result = stem.observed(completed, reason: stem.tally.providerFailure != nil
            ? .incomplete : completed.resolvedTerminalReason(dataRoot: remPinsDataRoot))
        result.providerFailure = stem.tally.providerFailure
        if result.terminalReason == .replyCompleted {
            result.quietReflection = quietClass
            if result.reply == reply, stem.owed.replayedArrivals.isEmpty, stem.owed.steeringOffers.isEmpty,
               stem.sessionId.map(ChatTurnSteering.hasPersonWaiting) != true, let closing = stem.part.closingRow() {
                result.answerEdge = stem.part.answerEdge(in: reply, from: closing)
                if reply == stem.part.answered, let saved = closing["readOn"],
                   let choice = try? saved.decoded(as: HeardTo.Return.self), choice.matches(reply),
                   choice.question == stem.turn.rows.pinnedUserMessageID, choice.answer == stem.turn.rows.heardTo?.answer {
                    result.readOn = choice
                }
            }
        }
        return result
    }

    func reflectionReading(_ stem: TurnStem, closing words: String) async -> JSONValue? {
        let turn = stem.turn
        let reply = Self.joinedProse(stem.voice.retainedProse, stem.part.answered + words)
        let execution = turn.execution
        let interrupted = stem.part.log.contains { row in
            let event = row.objectValue?["event"]?.objectValue
            return row.objectValue?["arrival"] != nil || event?["type"] == .string("observation")
                || event?["type"] == .string("provider_failure") || event?["ok"] == .bool(false)
        }
        let crossedWake = turn.attended?.objectValue?["happenings"]?.arrayValue?.contains { happening in
            if let crossed = happening.objectValue?["crossed"], crossed != .null { return true }
            return false
        } == true
        let routine = !stem.work.thinking && !crossedWake && stem.tally.dispatches.isEmpty && execution?.hasFiledPromise == false && execution?.waitingForApproval == false
            && execution?.waitingInteraction == nil && stem.tally.providerFailure == nil && turn.resumingCheckpoint == nil
            && stem.tally.counters.failedProviderAttemptCount == 0 && !interrupted && turn.peerSteering?.checkpointSources.isEmpty != false
        return await memoryPromoter?.reflectionReading(user: stem.userMessage, reply: reply, session: stem.sessionId,
            surface: stem.surface, standingAgent: turn.standingBot?.name, turn: turn, routine: routine,
            holdsPromises: turn[HeardPromises.self]?.held.isEmpty == false)
    }

    private static func appendReminder(_ reminder: TurnStem.Reminder, to stem: TurnStem) {
        Self.appendStructuredUserNudge(reminder.text, to: &stem.wire.conversation)
        guard case .text(let sent)? = stem.wire.conversation.last?.content.last else { return }
        var pending = reminder
        pending.text = sent
        stem.owed.reminders.append(pending)
    }

    private func runAppEffects(_ stem: TurnStem, _ first: TurnProgram.App) async throws {
        await stem.wire.bookkeeping.value
        let batch = try stem.part.batch(first, current: stem.tally.round, turn: stem.turn)
        let authored = first.authored
        let ran: (calls: [ParsedToolCall], indices: [Int?], raw: String, codec: TextMarkerCodec?, boundary: LLMToolBoundaryReason?,
                  thoughts: RoundThoughts)
        if authored {
            let calls = try batch.map { item -> ParsedToolCall in
                guard let input = item.input else { throw TurnEngineError.turnPartFailed("Its own app effect lost its input.") }
                return ParsedToolCall(id: item.id, name: "app", input: input)
            }
            ran = (calls, [Int?](repeating: nil, count: calls.count), "", nil, nil, .init())
        } else {
            guard let round = stem.tally.round else { throw TurnEngineError.turnPartFailed("Its app effects came with no model round to run.") }
            let indices = batch.compactMap { $0.proposal?.index }
            ran = (indices.map { round.calls[$0] }, indices, round.raw, round.codec, round.boundary, round.thoughts)
            stem.tally.round?.thoughts = .init()
        }
        if authored && !stem.wire.cortexPrepared {
            let gathered = try await stem.dispatchContext()
            let context = stem.part.system.map { gathered.composing($0, tools: stem.part.offeredTools) } ?? gathered
            stem.wire.ctx = context
            stem.wire.resolvedTurnContext = context
            if let lineage = context.historyReplaySpec?.strand { stem.owed.momentsMet.opened(lineage) }
            stem.wire.providerTools = ProviderToolNameMap(context.toolSchemas)
            if stem.wire.imageRound == nil {
                let prior = try stem.toolCallCodec.providerMessages(stem.wire.conversation, records: stem.tally.dispatches)
                let request = try TurnStem.Wire.seeded(context, codec: stem.toolCallCodec)
                let messages = request.seed.following(.beforeSeeding(prior))
                let root = stem.turn.dataRoot
                let usage = try SessionRequestFit.usage(context.historyReplaySpec, sessionId: stem.sessionId ?? stem.runId ?? stem.turn.id,
                    model: context.modelId, provider: context.providerId, dataRoot: root)
                let size = try await SessionContextMeasurement.measure(request.measurement(of: messages), usage: usage,
                    model: context.modelId, providerID: context.providerId, dataRoot: root, call: Self.roundCall(stem))
                let pictures = TurnPictures(messages, opening: context.imageBlocks)
                stem.wire.imageRound = pictures.round(turn: stem.turn, window: stem.turnWindowTokens, size: size)
            }
        }
        let providerCalls = ran.calls
        let invocationIDs = batch.map(\.invocationID)
        stem.tally.hasToolWork = true
        stem.tally.counters.toolRoundCount += 1
        let roundStart = stem.tally.dispatches.count
        let holds = batch.map(\.held)
        stem.turn.replyChoices?.wrote(Self.joinedProse(stem.voice.retainedProse, stem.part.answered))
        let root = remPinsDataRoot ?? defaultDataRoot()
        let (ahead, read, asking) = filesForDispatch(providerCalls, indices: ran.indices, holds: holds, root: root, stem)
        async let readStanding = FileStanding.look(at: read, dataRoot: root, turn: asking)
        let expected = try await runToolDispatchRound(
            stem: stem,
            providerCalls: providerCalls, invocationIDs: invocationIDs, holds: holds,
            iterationRawText: ran.raw, thoughts: ran.thoughts,
            ctx: stem.wire.ctx, surface: stem.surface, sessionId: stem.toolSessionId ?? stem.sessionId,
            arrivalSessionId: stem.sessionId,
            tools: stem.tools, progress: stem.progress, conversation: &stem.wire.conversation,
            dispatches: &stem.tally.dispatches, providerTools: stem.wire.providerTools,
            cancelFlagPath: stem.cancelFlagPath,
            toolCallCodec: stem.toolCallCodec, markerCodec: ran.codec,
            toolBoundaryReason: ran.boundary, turn: asking, work: stem.work.with(\.imageRound, stem.wire.imageRound))
        let settled = stem.tally.dispatches.dropFirst(roundStart)
        if settled.isEmpty || settled.contains(where: { Self.leavesTelling($0, turn: stem.turn) }) { stem.voice.awaitAnswer() }
        stem.wire.boundPictures(surface: stem.surface, sessionID: stem.sessionId, turn: stem.turn)
        stem.tally.previousRoundFailed = holds.contains { $0 != nil } || settled.contains {
            ToolLoopTraceObservation.attempt($0.result) == .failed
        }
        if let reminded = await cameToMind(after: ResultReading.offered(settled, in: stem.wire.conversation),
                                           preparedTurn: stem.wire.resolvedTurnContext.fluidContextTurn, turn: stem.turn, held: &stem.owed.cameToMindHeld,
                                           answered: stem.owed.missesAnswered,
                                           sessionId: stem.sessionId, surface: stem.surface) {
            Self.appendReminder(reminded, to: stem)
        }
        var following = settled.makeIterator()
        let paired = providerCalls.map { ($0, ToolCallParser.isIgnorableToolName($0.name) ? nil : following.next()) }
        let files = await fileFacts(after: paired, ahead: ahead, read: await readStanding, stem)
        if let files { Self.appendStructuredUserNudge(files.words, to: &stem.wire.conversation) }
        if !authored, let beside = stem.owed.metBeside.take(), let callID = settled.last?.id {
            Self.appendReminder((callID, beside.words, [beside.id], [], beside.owner, [], []), to: stem)
        }
        try stem.partRounds.endRound()
        if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) { throw stem.stopCarryingPartial() }
        var results: [JSONValue?] = []
        let operations = DoorOperations.take(from: stem.turn, invocations: invocationIDs)
        var events = paired.indices.map { slot -> JSONValue in
            let (call, record) = paired[slot]
            let index = ran.indices[slot]
            results.append(record?.result)
            let reply = record.map { ToolResult($0.result) }
            var event: [String: JSONValue] = ["type": .string("result"), "id": .string(call.id),
                "name": .string(call.name), "ok": .bool(reply.map {
                    ChatToolOutcome.outputLooksSuccessful($0.payload, verdict: $0.outcome)
                } ?? false)]
            event["index"] = index.map { JSONValue.int(Int64($0)) }
            if index == nil, let reply { event["result"] = .object(["status": .string(reply.outcome.receipt.status)]) }
            event["waiting"] = record.flatMap { Self.waitingOn($0.result) }
            event["effect"] = record.flatMap { Self.effect($0.result) }.map(JSONValue.string)
            event.merge(operations[slot]) { _, value in value }
            return .object(event)
        }
        var facts: [String: JSONValue] = ["answerAsked": .bool(stem.voice.answerAsked)]
        if let last = events.indices.last, case .object(var event) = events[last], results.contains(where: { Self.standingWords($0) != nil }) {
            let arrived = !stem.owed.replayedArrivals.isEmpty || !stem.owed.steeringOffers.isEmpty
                || stem.sessionId.map(ChatTurnSteering.hasPersonWaiting) == true
            let closing = !arrived && files?.unsettled != true && ran.boundary == nil ? Self.closingWords(results) : nil
            if let words = closing, !(try await crossedReturn(stem, withdrawingTo: stem.voice.visibleText)) {
                event["say"] = .string(words)
                if results.count == 1, results[0]?.objectValue?["said"]?.objectValue?["readOn"] == .bool(true),
                   stem.wire.ctx.readOnLine != nil, let cut = stem.turn.rows.heardTo,
                   let question = cut.question, question == stem.turn.rows.pinnedUserMessageID,
                   !stem.part.log.contains(where: { $0.objectValue?["arrival"] != nil }) {
                    facts["readOn"] = try JSONValue.fromEncodable(HeardTo.Return(question: question, answer: cut.answer, reply: words))
                }
                if results.count == 1, let form = results[0]?.objectValue?["returned"]?.objectValue?["say"], form.objectValue != nil {
                    facts["answerEdge"] = form
                }
                event["reflect"] = await reflectionReading(stem, closing: words)
                events[last] = .object(event)
            } else if closing != nil {
                Self.appendStructuredUserNudge(TurnObservation.crossedDraft, to: &stem.wire.conversation)
            } else {
                Self.appendStructuredUserNudge("The words you gave as say were not said: "
                    + (arrived ? "a message arrived" : files?.unsettled == true ? "how a file stands came back with it" : ran.boundary != nil ? "that reply did not come whole"
                        : "another call of that reply has none that stand") + ". Say what holds now.",
                    to: &stem.wire.conversation)
            }
        }
        let unconfirmed = await stem.work.checkpoint?.pending ?? []
        try await stem.part.deliver(events, invocations: invocationIDs, expected: expected, unconfirmed: unconfirmed,
                                    facts: facts, turn: stem.turn)
    }

    private func prepareModelCall(_ stem: TurnStem, note: String?) async throws {
        if let system = stem.part.system, !stem.wire.cortexPrepared || system != stem.wire.composed.system || stem.part.offeredTools != stem.wire.composed.tools {
            let first = !stem.wire.cortexPrepared
            await stem.wire.bookkeeping.value
            let gathered = try await stem.dispatchContext()
            let additional: ConversationPrefixSeeding.Additional
            if first {
                additional = .beforeSeeding(stem.wire.conversation)
                stem.wire.resolvedTurnContext = gathered
                stem.wire.resolvedTurnContext.brought = try await broughtToOpening(stem)
            } else {
                additional = try ConversationPrefixSeeding.additionalMessages(in: stem.wire.conversation, after: stem.wire.prefixSeed)
            }
            stem.wire.resolvedTurnContext.toolSchemas = gathered.toolSchemas
            let conversation = OpenedSelf.conversation(stem.wire.resolvedTurnContext, session: stem.sessionId, turn: stem.turn)
            let opening = OpenedSelf.opening(system, in: conversation)
            stem.wire.opening = opening.stable
            stem.wire.resolvedTurnContext = stem.wire.resolvedTurnContext.composing(opening, tools: stem.part.offeredTools)
            if first {
                let context = stem.wire.resolvedTurnContext
                if ChatGPTTransport.cachesOnlyWholeEarlierInputs(context.providerId), let session = stem.sessionId,
                   WorkConversation.handle(session) != nil, let run = stem.runId, !run.isEmpty,
                   stem.replacementUserMessageID == nil, context.historyReplaySpec?.currentUser == nil,
                   let missing = stem.turn[TurnRunner.HiddenInputWithoutRow.self] {
                    stem.wire.resolvedTurnContext.opensWithoutReplayRow = missing.stillMissing(sessionID: session, runID: run, dataRoot: stem.dataRoot)
                }
                Self.fireContextReady(surface: stem.surface, context: context, sessionId: stem.sessionId, turn: stem.turn)
            }
            let request = try TurnStem.Wire.seeded(stem.wire.resolvedTurnContext, codec: stem.toolCallCodec)
            stem.wire.reseed(request, messages: request.seed.following(additional),
                afterToolRound: stem.tally.counters.toolRoundCount > 0, turn: stem.turn,
                prefixSink: stem.prefixSink, surface: stem.surface, sessionId: stem.sessionId,
                runId: stem.runId, replacementUserMessageID: stem.replacementUserMessageID, dataRoot: stem.dataRoot)
            if !first || stem.work.fit == nil || stem.sessionId == nil || stem.prefixSink?.marksRequestShapeUnmeasured == true {
                stem.wire.startBookkeeping()
            }
            stem.wire.composed = (.some(system), stem.part.offeredTools)
            if stem.owed.contextDeliveryOwed {
                stem.owed.commitInstructionDelivery = try pendingInstructionDelivery(in: stem.wire.resolvedTurnContext, sessionID: stem.sessionId,
                                                                                    openingBody: stem.part.openingBody)
            }
        }
        if stem.toolCallCodec == .textMarkers, stem.wire.wireSystem.segments == nil {
            throw ProviderRoutingError.configurationFailed(
                "The text-marker request requires coherent system segments; its offered tool contract was not assembled.")
        }
        if let note, !note.isEmpty {
            Self.appendStructuredUserNudge(note, to: &stem.wire.conversation)
        }
    }


    private static func leavesTelling(_ record: TurnEngineResult.ToolDispatchRecord, turn: Turn) -> Bool {
        leavesReading(record.result) || (try? AppActionBinding.action(tool: record.name, input: record.input, turn: turn))?.isOwnKeeping != true
    }

    func live(_ stem: TurnStem, _ text: String) async {
        let starts = stem.voice.liveBreakOwed || stem.voice.liveLast == nil
        let text = starts ? text.drop(while: \.isWhitespace) : text[...]
        guard let last = text.last else { return }
        if starts, let previous = stem.voice.liveLast {
            await stem.progress?(.delta(previous.isNewline ? "\n" : "\n\n"))
        }
        stem.voice.liveBreakOwed = false
        stem.voice.liveLast = last
        await stem.progress?(.delta(String(text)))
    }

    func readArrivals(_ stem: TurnStem, keeping prose: String = "", retaining spoken: String? = nil) async throws -> [ChatTurnSteering.Offer] {
        guard let sessionId = stem.sessionId, !sessionId.isEmpty else { return [] }
        var offers = try await ChatTurnSteering.shared.drain(sessionId: sessionId, cancelFlagPath: stem.cancelFlagPath)
        if Task.isCancelled || ChatCancelFlag.isRaised(stem.cancelFlagPath) { throw stem.stopCarryingPartial() }
        guard !offers.isEmpty else { return [] }
        stem.voice.awaitAnswer()
        if let spoken { stem.retainProse(spoken) }
        stem.wire.keep(prose: prose)
        for index in offers.indices {
            var offer = offers[index]
            if offer.arrival.row != .hidden, !offer.arrival.cardAnswer, offer.work == nil {
                let crossing = await CrossedMessage.take(offer.turn, in: sessionId, reader: stem.turn, prose: stem.voice.visibleText)
                offer.reading.text = ChatTurnSteering.deliveryText(offer.reading.text, words: offer.arrival.words, turn: offer.turn, crossing: crossing)
                if let hearing = stem.turn[HeardPromises.self] {
                    let promises = await hearing.joined(offer, session: sessionId, reader: stem.turn, flow: contextFlow)
                    if !promises.isEmpty { offer.reading.text += "\n\n" + promises }
                }
                offers[index] = offer
            }
            if let work = offer.work {
                try await MindStream.readWork(work.batch.deliveryID, run: offer.turn.run, words: offer.arrival.words, on: sessionId, reader: stem.turn)
            }
            if let pages = offer.turn[PDFPagesRead.self] { stem.turn[PDFPagesRead.self]?.take(pages) }
            let blocks = try await offer.reading.blocks(for: stem.turn)
            try stem.part.readArrival(offer)
            stem.owed.steeringOffers.append(offer)
            ConversationPrefixSeeding.appendUser(blocks, to: &stem.wire.conversation)
        }
        return offers
    }

    func observe(_ stem: TurnStem, _ kind: TurnObservation.Kind, kept: String = "",
                 unstarted: (calls: [ParsedToolCall], arrival: WaitingArrival)? = nil) async throws {
        TurnObservation.apply(kind, kept: kept, to: &stem.wire.conversation, surface: stem.surface, turn: stem.turn)
        var text = TurnObservation.text(kind)
        if let unstarted, !unstarted.calls.isEmpty {
            let note = "These proposed calls did not start: " + unstarted.calls.map { $0.name + " (" + $0.id + ")" }.joined(separator: ", ")
                + ". Read the \(unstarted.arrival.subject) before deciding what to do next."
            Self.appendStructuredUserNudge(note, to: &stem.wire.conversation)
            text += " " + note
            TurnTraceBus.fireFromContext(kind: "turn.proposalSkipped", surface: stem.surface, payload: .object([
                "reason": .string("person_arrival"), "calls": .array(unstarted.calls.map {
                    .object(["id": .string($0.id), "name": .string($0.name)])
                }), "effects": .string("none"),
            ]), turn: stem.turn)
            if stem.surface == "chat" {
                for call in unstarted.calls {
                    await stem.progress?(.unstartedStep(id: call.id, name: ToolNameAliases.shown(call.name, input: .object(call.input)).name,
                        disposition: .withdrawnBeforeStart))
                }
            }
        }
        var event: [String: JSONValue] = ["type": .string("observation"), "text": .string(text)]
        if case .draftLimit(let bytes) = kind { event["draft_bytes"] = .int(Int64(bytes)) }
        try await stem.part.deliver([.object(event)], facts: [
            "observation": .string(TurnObservation.code(kind)), "answerAsked": .bool(stem.voice.answerAsked),
            "violations": .int(Int64(stem.tally.counters.protocolViolationStreak)),
        ], turn: stem.turn)
    }

    func capture(_ stem: TurnStem, starting: Set<String> = []) async throws {
        let turn = stem.turn
        let captured = await stem.work.checkpoint?.capture(
            prose: stem.voice.retainedProse,
            commentaryCharacters: stem.voice.workingCommentaryCharacters, log: stem.part.log,
            starting: starting, turn: turn)
        if !stem.owed.steeringOffers.isEmpty || !stem.owed.replayedArrivals.isEmpty {
            guard stem.work.checkpoint != nil else {
                throw ChatTurnSteering.Unconfirmed(cause: ChatOrchestrationError.underlying(
                    "What joined this turn could not be saved with it, so it still waits where it arrived. "
                        + "This turn has no checkpoint."))
            }
            guard let saved = captured else { return }
            do { try await MindStream.claimSteeredArrivals(in: saved, reader: turn) }
            catch is CancellationError { throw CancellationError() }
            catch { throw ChatTurnSteering.Unconfirmed(cause: error) }
        }
    }

    func providerFailed(_ stem: TurnStem, _ error: Error, emitted: Bool, turn: Turn) async throws {
        let id = "provider-reply:" + UUID().uuidString
        let provider = stem.wire.ctx.providerId ?? turn.admission?.provider ?? "unresolved"
        let failure = ProviderFailure.repair(error, provider: provider, model: stem.wire.ctx.modelId, surface: stem.surface)
        let next = failure.nextCall.flatMap { try? JSONValue.parse(Data($0.utf8)) }
        var calls: [ParsedToolCall] = []
        if case .object(let call)? = next, case .string(let tool)? = call["tool"], case .object(let input)? = call["input"] {
            calls = [ParsedToolCall(id: id, name: tool, input: input)]
        }
        stem.tally.round = (stem.part.log.count, calls, "", nil, nil, .init())
        let reply = ToolResult(ChatToolOutcome.failure(error: failure))
        let remedy = reply.remedy ?? .null
        let landed = stem.tally.dispatches.contains { ActDid.inOrder($0.result).contains { $0 != .looked } }
        let cause = ProviderFailure.classify(error)
        if cause == .emptyCompletion { stem.tally.counters.emptyReplyRoundCount += 1 }
        let detail = cause?.errorDescription ?? failure.message
        stem.tally.providerFailure = detail
        let said = detail
            + (landed ? " Some steps had already run before it stopped." : "")
        await stem.progress?(.notice(kind: "provider_failure", text: said))
        do {
            try await stem.part.deliver([.object(["type": .string("provider_failure"), "provider": .string(provider),
                "model": .string(stem.wire.ctx.modelId), "text": .string(said), "detail": .string(failure.message), "remedy": remedy,
                "code": failure.code.map(JSONValue.string) ?? .null,
                "work": .string(emitted || landed || ProviderFailure.report(error)?.work == .ranPartly
                    ? ProviderFailure.WorkState.ranPartly.rawValue : ChatTurnFailure.work(for: error)),
                "owed": .bool(failure.owner != nil && !failure.personDecides),
                "calls": .array(calls.map { .object(["id": .string($0.id), "name": .string($0.name), "input": .object($0.input)]) })])], turn: turn)
        } catch { throw TurnEngineError.streamInterrupted(partial: stem.voice.visibleText, underlying: failure) }
    }

    func budgetSpent(_ stem: TurnStem, reason: TurnTokenBudget.Spent, emitted: Bool, turn: Turn) async throws {
        if reason == .unmeasured {
            try await providerFailed(stem, ProviderFailure.Diagnostic(cause: .outputLimit, detail: reason.rawValue,
                repair: ToolFailureError(reason.rawValue, effects: .none)), emitted: emitted, turn: turn)
            return
        }
        let name = turn.standingBot?.name ?? turn.botContract?.name
        let amount = turn.tokenBudget.map { " (\($0.allowance) tokens)" } ?? ""
        try await providerFailed(stem, ProviderFailure.Diagnostic(cause: .outputLimit, detail: "per-run output token limit spent",
            repair: ToolFailureError(
                """
                    This run's output token limit\(amount) is spent; what was written stays and no \
                    further model call runs in this run.
                    """,
                effects: .none, owner: name.map { "helper \($0)'s budget" } ?? "this run's caller",
                tap: name.map { "Helpers → \($0) → Edit → Output tokens per run" }, personDecides: true)),
            emitted: emitted, turn: turn)
    }
}
