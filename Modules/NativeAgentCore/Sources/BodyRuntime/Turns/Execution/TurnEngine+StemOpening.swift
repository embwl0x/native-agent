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
// Blueprint: | `TurnEngine+StemOpening.swift` | Open the turn and resume its checkpoint with saved receipts, arrival facts and any consumed draft correction before committing delivery |

extension TurnEngine {
    func openPart(_ part: inout TurnProgram, gathered: TurnContext, surface: String, turn: Turn) async throws -> Bool {
        var inFlight = false
        if part.log.isEmpty {
            let posture: String
            do {
                let policy = try await TrustCenter(dataRoot: remPinsDataRoot ?? defaultDataRoot()).loadTrustPolicyChecked()
                switch PermissionLaw.posture(policy) {
                case .fullMac: posture = "full_mac"
                case .work: posture = "work"
                case .readOnly: posture = "safe"
                }
            } catch { posture = "unreadable: " + error.localizedDescription }
            var message: [String: JSONValue] = [
                "type": .string("message"), "text": .string(gathered.userMessage), "surface": .string(surface),
                "door": .string(turn.arrivalSurface(authorizing: surface)),
                "attachments": .array(gathered.imageBlocks.compactMap {
                    if case .image(_, _, let name, _) = $0 { .string(name ?? "image") } else { nil }
                }),
                "who": .string(turn.originPrincipal),
                "verified": turn.envelope?.verifiedUserId.map(JSONValue.string) ?? .null,
                "trust": .string(turn.untrustedSteering ? "untrusted" : "trusted"),
                "steered_by": .array((turn.peerSteering?.checkpointSources ?? []).map(JSONValue.string)),
                "posture": .string(posture),
            ]
            if let attended = turn.attended { message["attended"] = attended }
            Self.addArrivalFacts(to: &message, opening: gathered, turn: turn)
            try await part.deliver([.object(message)], turn: turn)
        } else {
            inFlight = try await part.resume(turn: turn)
        }
        return inFlight
    }

    private static func addArrivalFacts(to message: inout [String: JSONValue], opening: TurnContext, turn: Turn) {
        if let relay = (turn.afterTurnOrigin?.attribution ?? turn.messageAttribution)?.relay.surface,
           !relay.isEmpty, relay != "unknown" {
            message["relayed_through"] = .string(relay)
        }
        if let said = turn[FramedReply.Held.self]?.body.value ?? turn.queryUserMessage, said != opening.userMessage {
            message["said"] = .string(said)
        }
        if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !build.isEmpty {
            message["build"] = .string(build)
        }
        let now = Calendar.current.dateComponents([.hour, .minute, .weekday], from: Date())
        if let hour = now.hour, let minute = now.minute, let weekday = now.weekday {
            message["local_time"] = .object(["hour": .int(Int64(hour)), "minute": .int(Int64(minute)), "weekday": .int(Int64(weekday))])
        }
        let isThought = MindStream.boundThoughtID(turn) != nil
        if isThought,
           let happenings = turn.attended?.objectValue?["happenings"]?.arrayValue, happenings.count == 1,
           let kind = happenings.first?.objectValue?["kind"]?.stringValue,
           kind == Happening.Kind.moment.rawValue || kind == Happening.Kind.returned.rawValue {
            message["wake"] = .object(["kind": .string(kind)])
        }
        if let woken = turn[WorkConversation.Wake.self] {
            var wake: [String: JSONValue] = ["kind": .string(woken.kind.rawValue)]
            if let trigger = woken.trigger {
                let reason = switch trigger {
                case .at: "at"
                case .happening: "happening"
                case .desk: "desk"
                case .row: "row"
                case .first: "first"
                case .settled: "settled"
                case .signal: "signal"
                case .news: "news"
                }
                wake["trigger"] = .string(reason)
            }
            message["wake"] = .object(wake)
        } else if !isThought, message["door"] == .string(Attention.stream) {
            message["wake"] = .object(["kind": .string(Happening.Kind.returned.rawValue)])
        }
        if let answer = opening.answerObligation, !isThought { message["answer"] = .string(answer.phase.rawValue) }
        if let route = turn.replyRoute, !route.surface.isEmpty { message["reply_through"] = .string(route.surface) }
    }

    func openStem(part: TurnProgram, dispatchTrace: inout ContextStageTrace, surface: String, userMessage: String,
                  sessionId: String?, toolSessionId: String?, runId: String?, llm: any LLMClient, tools: any ToolDispatchClient,
                  gathered: TurnContext, progress: ToolProgress?, onDelivery: (@Sendable () async -> Void)?, cancelFlagPath: URL?,
                  providerAdmission: (@Sendable () async throws -> Void)?, startNs: UInt64, restarted: TurnCheckpoint?,
                  turn: Turn, work: ChatTurnWork, call: LLMCall, partRounds: AbilityRounds) async throws -> TurnStem {
        let opening = part.log.first?.objectValue?["event"]?.objectValue
        let call = call.with(\.allowsSilentCompletion, call.allowsSilentCompletion
            || (opening?["type"] == .string("message") && opening?["attended"]?.objectValue != nil))
        try Task.checkCancellation()
        dispatchTrace.record(.turnPart, since: startNs)
        var replayedArrivals: Set<String> = []
        if let restarted, let sessionId {
            replayedArrivals = Set(try part.arrivalIDs().keys)
            if sessionId != Attention.stream {
                for arrival in try restarted.attentionArrivals() where replayedArrivals.contains(arrival.runID) {
                    try await MindStream.readWork(arrival.id, run: arrival.runID, words: arrival.words, on: sessionId, reader: turn)
                }
            }
            await ChatTurnSteering.shared.restoreReadings(replayedArrivals, sessionId: sessionId)
        }
        let codecStart = DispatchTime.now().uptimeNanoseconds
        let toolCallCodec = try ToolCallCodec.admitted(turn)
        dispatchTrace.record(.toolCodec, since: codecStart)
        let preparedDispatchTrace = dispatchTrace
        let remainderStart = DispatchTime.now().uptimeNanoseconds
        let requestStarted = Atomic(false)
        let requestDispatched: @Sendable () -> Void = {
            guard !requestStarted.exchange(true, ordering: .acquiringAndReleasing) else { return }
            var trace = preparedDispatchTrace
            trace.record(.dispatchRemainder, since: remainderStart)
            trace.emit(kind: "turn.dispatch.summary", surface: surface)
            TurnLifecycleTelemetry.emit(.providerRequestStarted, surface: surface, sessionId: sessionId,
                                        observedBy: "transport.dispatch", flags: ["initialRequest": true], turn: turn)
        }
        let turnBudget = try ContextBudgetPolicy.resolve(turn: turn)
        guard let turnWindowTokens = turnBudget.windowTokens else {
            throw ProviderRoutingError.configurationFailed("The admitted model's default window is unavailable.")
        }
        let lastRound = part.log.last { row in
            ["model", "provider_failure"].contains(row.objectValue?["event"]?.objectValue?["type"]?.stringValue ?? "")
        }?.objectValue?["event"]?.objectValue
        let tally = TurnStem.Tally(providerFailure: lastRound?["type"] == .string("provider_failure") ? lastRound?["text"]?.stringValue ?? "" : nil)
        tally.counters = TurnEngineResult.LoopCounters(restoring: part.log)
        return TurnStem(surface: surface, userMessage: userMessage, sessionId: sessionId, toolSessionId: toolSessionId, runId: runId,
            llm: llm, tools: tools, progress: progress, onDelivery: onDelivery, cancelFlagPath: cancelFlagPath,
            providerAdmission: providerAdmission, startNs: startNs, turn: turn, work: work, call: call,
            partRounds: partRounds, toolCallCodec: toolCallCodec, turnBudget: turnBudget, turnWindowTokens: turnWindowTokens,
            prefixSink: work.prefixTelemetry, requestDispatched: requestDispatched,
            dataRoot: remPinsDataRoot, part: part,
            wire: TurnStem.Wire(opening: gathered, resuming: restarted != nil || lastRound != nil),
            owed: TurnStem.Owed(replayedArrivals: replayedArrivals),
            voice: TurnStem.Voice(), tally: tally)
    }

    typealias SavedDispatch = (name: String, invocationID: String?, isError: Bool, record: TurnEngineResult.ToolDispatchRecord)

    static func savedDispatch(_ row: HistoryChatMessage) throws -> SavedDispatch {
        var metadata: [String: JSONValue] = [:]
        if case .object(let fields)? = try row.passing(), case .object(let saved)? = fields["metadata"] { metadata = saved }
        let name = if case .string(let saved)? = metadata["toolName"] { saved } else { "unknown" }
        let invocationID = metadata["toolInvocationId"]?.nonemptyString
        let result = TurnRunner.replayToolResult(in: metadata)
        let input: [String: JSONValue]
        if case .string(let raw)? = metadata["inputJSON"],
           case .object(let saved)? = try? JSONValue.parse(Data(raw.utf8)) { input = saved }
        else { input = ["_transcript_input": .string("Tool input truncated in transcript.")] }
        let ranCall: (tool: String, input: [String: JSONValue])
        if case .object(let saved)? = metadata["ranCall"],
           case .string(let tool)? = saved["tool"], case .object(let args)? = saved["input"] {
            ranCall = (tool, args)
        } else {
            throw ChatOrchestrationError.underlying("""
                The resumed turn's saved tool receipt has no execution-time ranCall identity. Repair the checkpoint's receipt; no tool \
                binding was inferred.
                """)
        }
        let record = TurnEngineResult.ToolDispatchRecord(id: "toolu_replay_" + (invocationID ?? UUID().uuidString),
            name: ranCall.tool == "image_generate" && metadata["generatedImages"] != nil ? "image_generate" : name, input: input,
            ranCall: ranCall, result: result.payload, allowsReadBack: result.payload.objectValue?["full_result_in_transcript"] != .bool(false))
        return (name, invocationID, result.isError, record)
    }

    private func replayConversation(_ stem: TurnStem, receipts: [SavedDispatch]) async throws {
        var byID: [String: Int] = [:]
        for (index, receipt) in receipts.enumerated() {
            if let id = receipt.invocationID { byID[id] = index }
        }
        var positions: [Int: Int] = [:]
        for (index, row) in stem.part.log.enumerated() {
            if let id = row.objectValue?["start"]?.objectValue?["invocationID"]?.nonblankString {
                positions[index] = byID.removeValue(forKey: id)
            }
        }
        let matched = Set(positions.values)
        var replay: [LLMMessage] = []
        func append(_ saved: SavedDispatch) throws {
            let id = saved.record.id ?? ""
            let providerName = stem.wire.providerTools.providerName(forInternalName: saved.name) ?? ProviderToolNameMap.providerName(for: saved.name)
            replay.append(try stem.toolCallCodec.replayedCall(id: id, name: providerName, input: saved.record.input))
            let result = Self.modelReceipt(saved.record.result, name: saved.name, input: saved.record.input)
            let body = try result.stringValue ?? result.receiptText(first: ActCame.key)
            replay.append(contentsOf: LocalToolImage.continuation([
                .toolResult(toolUseId: id, content: body, isError: saved.isError),
            ]))
        }
        for index in receipts.indices where !matched.contains(index) { try append(receipts[index]) }
        let prose = stem.voice.retainedProse
        var rest = prose[...], through = 0
        for (index, row) in stem.part.log.enumerated() {
            if let cut = row.objectValue?["keptEnd"] {
                guard let end = cut.exactIntegerValue, end > through,
                      let stop = rest.index(rest.startIndex, offsetBy: end - through, limitedBy: rest.endIndex) else {
                    throw TurnEngineError.turnPartFailed("The saved speech doesn’t match its turn checkpoint.")
                }
                replay.append(.assistantText(String(rest[..<stop]).trimmingCharacters(in: .whitespacesAndNewlines)))
                rest = rest[stop...]
                through = end
            } else if let slot = positions[index] {
                try append(receipts[slot])
            } else if let arrival = row.objectValue?["arrival"] {
                guard arrival.objectValue?["run"]?.stringValue != nil, arrival.objectValue?["words"]?.stringValue != nil else {
                    throw TurnEngineError.turnPartFailed("The saved arrival reading is incomplete; repair its turn checkpoint.")
                }
                let reading = try arrival.decoded(as: ChatTurnSteering.Reading.self)
                let blocks = try await reading.blocks(for: stem.turn)
                ConversationPrefixSeeding.appendUser(blocks, to: &replay)
            }
        }
        if !rest.isEmpty {
            guard through == 0 else { throw TurnEngineError.turnPartFailed("The saved speech has no final position.") }
            replay.append(.assistantText(prose))
            stem.part.kept(through: prose.count)
        }
        stem.wire.conversation.append(contentsOf: replay)
    }

    private func unresolvedCalls(_ stem: TurnStem, invocationIDs: [String?]) -> ([TurnProgram.StartedCall], Int?) {
        let log = stem.part.log
        let logged = log.reduce(0) { count, row in
            guard let event = row.objectValue?["event"]?.objectValue else { return count }
            if event["type"] == .string("resumed"), case .int(let steps)? = event["steps"] { return max(count, Int(steps)) }
            guard row.objectValue?["transcript"] != .bool(false), event["type"] == .string("result"),
                  event["transcript"] != .bool(false), case .string(let name)? = event["name"],
                  !ToolCallParser.isIgnorableToolName(name) else { return count }
            return count + 1
        }
        func shape(_ name: String, _ input: [String: JSONValue]) -> JSONValue {
            let input = input.filter { !$0.key.hasPrefix("__") }
            if name == "app", case .string(let action)? = input["action"], input.keys.allSatisfy({ ["action", "args"].contains($0) }) {
                return .object(["name": .string(action), "input": input["args"] ?? .object([:])])
            }
            return .object(["name": .string(name), "input": .object(input)])
        }
        let records = stem.tally.dispatches
        var remaining = Array(records.indices.dropFirst(logged))
        var uncertain: [TurnProgram.StartedCall] = []
        var unknownReceipt: Int?
        for var call in stem.part.uncertain.reversed() {
            if call.held != nil, call.invocationID != nil { continue }
            let match: Int?
            if let id = call.invocationID {
                match = invocationIDs.firstIndex { $0 == id }
            } else {
                let asked = shape(call.name, call.input)
                match = remaining.first { index in
                    let record = records[index]
                    if let id = call.id, record.result.objectValue?["reason"] == .string("interrupted_after_start"),
                       let saved = record.result.objectValue?["callID"]?.stringValue { return id == saved }
                    return shape(record.name, record.input) == asked
                }
            }
            if let match {
                remaining.removeAll { $0 == match }
                let result = records[match].result
                let reply = ToolResult(result)
                guard result.objectValue?["reason"] == .string("interrupted_after_start")
                    || ((reply.outcome == .cancelled || reply.outcome == .unknown) && !ChatToolOutcome.neverRan(result)
                        && ActDid.inOrder(result).isEmpty) else { continue }
                if reply.effects == .unknown && ActDid.inOrder(result).isEmpty { unknownReceipt = match + 1 }
                call.invocationID = invocationIDs[match]
            }
            uncertain.append(call)
        }
        return (Array(uncertain.reversed()), unknownReceipt)
    }

    func replayRestart(_ stem: TurnStem, _ restarted: TurnCheckpoint, inFlight: Bool) async throws {
        guard restarted.hiddenInput != nil || stem.work.resumed.asked else {
            throw ChatOrchestrationError.underlying("The resumed turn's saved user message is missing; repair its transcript.")
        }
        let receipts = try stem.work.resumed.dispatches.map { try $0.get() }
        let invocationIDs = receipts.map(\.invocationID)
        stem.tally.dispatches = receipts.map(\.record)
        stem.tally.hasToolWork = !receipts.isEmpty || stem.part.log.contains {
            $0.objectValue?["start"]?.objectValue?["id"]?.stringValue?.hasPrefix("app:") == true
        }
        for choice in restarted.replyChoices ?? [] {
            let root = remPinsDataRoot ?? defaultDataRoot()
            if await ChatGeneratedImageArtifacts.replyCopyStands(choice, dataRoot: root) {
                stem.turn.replyChoices?.restore(choice)
                continue
            }
            guard case .success(let file) = await SecurityCenter.fencedAttachment(choice.path, dataRoot: root, turn: stem.turn),
                  let copy = try? await ChatGeneratedImageArtifacts.replyCopy(of: file, dataRoot: root) else { continue }
            stem.turn.replyChoices?.restore(.init(path: copy.path, fromTurnImage: false, wordsBefore: choice.wordsBefore, shape: choice.shape, made: choice.made))
        }
        stem.voice.visibleText = restarted.keptProse
        stem.voice.retainedProse = restarted.keptProse
        stem.voice.workingCommentaryCharacters = min(max(0, restarted.workingCommentaryCharacters), stem.voice.retainedProse.count)
        let records = stem.tally.dispatches
        let refusedInvocationIDs = Set<String>(zip(invocationIDs, records).compactMap { id, record in
            PersistedToolReceipt.isNerveRefusal(record.result) ? id : nil
        })
        let unsettledHolds = stem.part.heldStarts.compactMap { call -> (call: ParsedToolCall, invocationID: String, words: String)? in
            guard let words = call.held, let id = call.invocationID, !refusedInvocationIDs.contains(id) else { return nil }
            return (ParsedToolCall(id: call.id ?? "", name: call.name, input: call.input), id, words)
        }
        let (uncertain, unknownReceipt) = unresolvedCalls(stem, invocationIDs: invocationIDs)
        let pending = Set(uncertain.compactMap(\.invocationID)).subtracting(invocationIDs.compactMap { $0 })
        await stem.work.checkpoint?.restorePending(pending)
        let catalog = try? await AppActions.inventory(dataRoot: stem.turn.dataRoot, turn: stem.turn)
        let names = TurnObservation.ActionNames(actions: catalog?.actions ?? [])
        let landedNames = records.compactMap { record -> String? in
            guard !ActDid.inOrder(record.result).isEmpty else { return nil }
            guard record.name == "app" else { return names.tool(record.name) }
            if let action = record.input["action"] { return names.action(action.stringValue) }
            if record.input["script"] != nil, let calls = record.result.objectValue?["calls"]?.arrayValue {
                let landed = calls.compactMap { call -> String? in
                    guard !ActDid.inOrder(call).isEmpty else { return nil }
                    return names.action(call.objectValue?["call"]?.stringValue)
                }
                if !landed.isEmpty { return landed.joined(separator: " + ") }
            }
            let actions = record.input["actions"]?.arrayValue ?? []
            let steps = (record.result.objectValue?["receipts"]?.arrayValue ?? []).compactMap { receipt -> String? in
                guard !ActDid.inOrder(receipt).isEmpty,
                      let action = ReceiptSteps.request(receipt.objectValue?["step"], in: actions)?["action"] else { return nil }
                return names.action(action.stringValue)
            }
            if !steps.isEmpty { return steps.joined(separator: " + ") }
            return names.tool(record.ranCall.tool)
        }
        let started = await TurnObservation.interruptions(uncertain, names: names, turn: stem.turn)
        let runningLanded = !stem.part.uncertain.isEmpty && uncertain.isEmpty
        try await replayConversation(stem, receipts: receipts)
        if !unsettledHolds.isEmpty {
            stem.turn.replyChoices?.wrote(Self.joinedProse(stem.voice.retainedProse, stem.part.answered))
            try await runToolDispatchRound(
                stem: stem,
                providerCalls: unsettledHolds.map(\.call), invocationIDs: unsettledHolds.map(\.invocationID), holds: unsettledHolds.map(\.words),
                iterationRawText: "", ctx: stem.wire.ctx, surface: stem.surface, sessionId: stem.toolSessionId ?? stem.sessionId,
                arrivalSessionId: nil, tools: stem.tools, progress: stem.progress, conversation: &stem.wire.conversation,
                dispatches: &stem.tally.dispatches, providerTools: stem.wire.providerTools, cancelFlagPath: stem.cancelFlagPath,
                toolCallCodec: stem.toolCallCodec, turn: stem.turn, work: stem.work)
            stem.wire.boundPictures(surface: stem.surface, sessionID: stem.sessionId, turn: stem.turn)
        }
        if let lastRound = stem.part.log.lastIndex(where: {
            let event = $0.objectValue?["event"]?.objectValue
            return event?["type"] == .string("model") && event?["calls"]?.arrayValue?.isEmpty == false
        }) {
            let replayedIDs = Set(unsettledHolds.map(\.invocationID))
            stem.tally.previousRoundFailed = stem.part.log.suffix(from: lastRound).contains { row in
                guard let id = row.objectValue?["start"]?.objectValue?["invocationID"]?.nonblankString else { return false }
                return refusedInvocationIDs.contains(id) || replayedIDs.contains(id)
            }
        }
        let settled = stem.tally.dispatches.count
        let moved = stem.work.resumed.moved
        let resumed = TurnObservation.Kind.restarted(moved: moved, stepsDone: settled,
            unknownStep: restarted.runningStep == nil || runningLanded ? unknownReceipt : settled + 1,
            landed: landedNames, started: started)
        let draft = TurnObservation.correctedDraft(in: stem.part.log)
            ? "This turn already dropped an oversized draft. Keep each new tool input under \(ModelRoundKernel.DraftLimit.bytes) bytes." : nil
        let observed = [draft, TurnObservation.text(resumed)].compactMap { $0 }
        if stem.wire.conversation.isEmpty { stem.wire.restart = observed.joined(separator: "\n\n") }
        else { for line in observed { Self.appendStructuredUserNudge(line, to: &stem.wire.conversation) } }
        TurnObservation.record(resumed, kept: restarted.keptProse, surface: stem.surface, turn: stem.turn)
        if !moved, !stem.voice.visibleText.isEmpty { await live(stem, stem.voice.visibleText) }
        if !stem.part.answered.isEmpty {
            stem.voice.liveBreakOwed = true
            if !moved { await live(stem, stem.part.answered) }
        }
        await stem.turn.replyChoices?.show(for: stem.turn)
        let asked = stem.part.log.last { row in
            row.objectValue?["answerAsked"] != nil || row.objectValue?["arrival"] != nil
        }?.objectValue?["answerAsked"] == .bool(true)
        stem.voice.awaitAnswer(asked: asked)
        if inFlight {
            var event: [String: JSONValue] = ["type": .string("resumed"),
                "text": .string(TurnObservation.text(resumed)), "steps": .int(Int64(settled))]
            event["effect"] = Self.effect(.object(["receipts": .array(stem.tally.dispatches.map(\.result))])).map(JSONValue.string)
            try await stem.part.deliver([.object(event)], turn: stem.turn)
        }
    }

    private func recordContextDelivery(_ stem: TurnStem, _ opened: TurnContext, input: String) {
        let preceding = stem.wire.bookkeeping, workspace = remPinsDataRoot
        let onDelivery = stem.owed.cognitiveContextDelivered ? stem.onDelivery : nil
        let sessionId = stem.sessionId, standing = stem.part.system?.stable ?? ""
        stem.wire.bookkeeping = Task {
            await preceding.value
            await opened.fluidContextTurn?.recordDelivery(standing: standing)
            await onDelivery?()
            if let workspace, let sessionId { await AgentWorkspaceNavigation.shared.markAnnounced(dataRoot: workspace, scope: sessionId, in: input) }
        }
    }

    func commitDelivery(_ stem: TurnStem, round: ModelRound? = nil) async throws {
        if let round, !round.readings.isEmpty {
            let delivered = round.readings
            round.readings.removeAll()
            stem.owed.resultsDelivered = stem.tally.dispatches.count
            try await commitReadings(delivered, in: stem)
        }
        if stem.tally.providerCallCount > 0 {
            if let round, !round.sheetsShown.isEmpty {
                let turn = stem.turn
                let event = TurnTraceEvent(turnId: turn.id, kind: TurnTracePersistLane.sheetsShown, sessionId: stem.sessionId,
                    surface: stem.surface, payload: .object(["sheets": .array(round.sheetsShown.sorted().map(JSONValue.string))]), turn: turn)
                try await TurnTracePersistLane(dataRootOverride: turn.dataRoot).appendChecked(event)
                turn.execution?.delivered(round.sheetsShown)
                round.sheetsShown.removeAll()
            }
            if let round, !round.workShown.isEmpty {
                stem.turn[AgentScreen.WorkDelivery.self]?.commit(round.workShown, root: stem.turn.dataRoot)
                round.workShown.removeAll()
            }
            if let round, !round.deliveredReminders.isEmpty {
                let delivered = round.deliveredReminders
                round.deliveredReminders.removeAll()
                for reminder in delivered {
                    reminder.owner.recordSelectionDelivery(reminder.ids)
                    try Self.recordDelivery(reminder.ids, in: reminder.owner, turn: stem.turn)
                    stem.hold(MemoryContext.lessons(among: reminder.ids, in: reminder.owner.generation))
                    stem.owed.missesAnswered.formUnion(reminder.misses)
                }
                try stem.part.show(delivered.flatMap(\.recalled))
            }
            if let round, !round.expansionPageReceipts.isEmpty {
                let delivered = round.expansionPageReceipts
                round.expansionPageReceipts.removeAll()
                if let prepared = stem.wire.resolvedTurnContext.fluidContextTurn {
                    try openedMemories(prepared.recordPageDelivery(delivered), in: prepared, stem: stem)
                }
            }
            if stem.owed.contextDeliveryOwed {
                stem.owed.contextDeliveryOwed = false
                let opened = stem.wire.resolvedTurnContext
                let input = Self.deliveredInput(opened)
                opened.accountReading?.delivered(in: input)
                opened.partsDelivery?(input)
                await stem.owed.commitInstructionDelivery?()
                stem.owed.commitInstructionDelivery = nil
                stem.owed.cognitiveContextDelivered = opened.cognitiveRuntimeContext.map { input.contains($0) } == true
                if stem.owed.cognitiveContextDelivered, let reminder = opened.cognitiveReminder {
                    stem.owed.cameToMindHeld.formUnion(reminder.atoms)
                }
                if let short = opened.settledMessage, let run = stem.runId, let whole = try stem.wire.prefixSeed.sentContext.userText {
                    stem.turn[SettledDocuments.self]?.deliver(.init(runID: run, whole: whole, short: short))
                }
                let shown = stem.part.recalled(in: input)
                try stem.part.show(shown)
                if let prepared = opened.fluidContextTurn {
                    let threshold = prepared.need.packetAtomExpandThresholdChars
                    var ids = Set(shown.map(\.id))
                    for item in prepared.packet.selectedItems {
                        let line = Self.renderPacketAtom(item, thresholdChars: threshold, clock: prepared.renderClock)
                        if item.expansionLead(thresholdChars: threshold)?.isEmpty != true, !line.isEmpty, input.contains(line) {
                            ids.insert(item.pointer.atomID)
                        }
                    }
                    try Self.recordDelivery(ids, in: prepared, turn: stem.turn, opening: true)
                }
                creditDeliveredMemories(opened)
                opened.met?.delivered(in: input)
                recordContextDelivery(stem, opened, input: input)
            }
        }
        guard let sessionId = stem.sessionId else { return }
        if !stem.owed.replayedArrivals.isEmpty {
            guard try await ChatTurnSteering.shared.markReplayedDelivered(stem.owed.replayedArrivals,
                sessionId: sessionId, checkpoint: stem.work.checkpoint) else {
                throw ChatOrchestrationError.underlying("Couldn't commit replayed arrival delivery; its reading remains owed.")
            }
            stem.owed.replayedArrivals = []
        }
        guard !stem.owed.steeringOffers.isEmpty else { return }
        let offers = stem.owed.steeringOffers
        guard try await ChatTurnSteering.shared.markDelivered(offers, sessionId: sessionId, checkpoint: stem.work.checkpoint) else {
            throw ChatOrchestrationError.underlying("Couldn't commit steering delivery; the message runs as its own turn.")
        }
        stem.owed.steeringOffers = []
        keepDocuments(offers.compactMap(\.document), stem, sessionId: sessionId)
    }

    private func keepDocuments(_ documents: [SettledDocuments.Document], _ stem: TurnStem, sessionId: String) {
        guard !documents.isEmpty else { return }
        for document in documents { stem.turn[SettledDocuments.self]?.deliver(document) }
        let preceding = stem.wire.bookkeeping, dataRoot = stem.dataRoot
        let model = stem.wire.ctx.modelId, provider = stem.wire.ctx.providerId
        stem.wire.bookkeeping = Task {
            await preceding.value
            for document in documents {
                await SentTurnContext(model: model, provider: provider, userText: document.whole)
                    .persist(sessionID: sessionId, runID: document.runID, replaying: nil, dataRoot: dataRoot)
            }
        }
    }
}
