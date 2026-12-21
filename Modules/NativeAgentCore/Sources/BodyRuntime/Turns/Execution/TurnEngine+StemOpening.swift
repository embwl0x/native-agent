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
        let said = opening.userMessage.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let line = line.trimmingCharacters(in: .whitespaces)
                return !(line.hasPrefix("[") && line.hasSuffix("]"))
            }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if said != opening.userMessage { message["said"] = .string(said) }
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
            var wake: [String: JSONValue] = ["kind": .string(kind)]
            if let trigger = turn[MindStream.CausalThoughtAdmission.self]?.step.causalWait?.trigger {
                let reason = switch trigger {
                case .at: "at"
                case .happening: "happening"
                case .desk: "desk"
                }
                wake["trigger"] = .string(reason)
            }
            message["wake"] = .object(wake)
        }
        if !isThought, message["door"] == .string(Attention.stream) {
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
        if restarted != nil, let sessionId {
            replayedArrivals = Set(try part.arrivalIDs().keys)
            await ChatTurnSteering.shared.restoreReadings(replayedArrivals, sessionId: sessionId)
        }
        let codecStart = DispatchTime.now().uptimeNanoseconds
        let toolCallCodec = try ToolCallCodec.forProvider(
            try await holding(turn.admitting(model: .some(gathered.modelId))) { turn in
                try await holding(turn.admitting(provider: .some(gathered.providerId ?? turn.admission?.provider))) { turn in
                    try await llm.servingProviderID(model: gathered.modelId,call: call.with(\.turn, turn))
                }
            }
        )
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
        let providerFailurePending = part.log.reversed().compactMap { row -> String? in
            guard case .object(let entry) = row, case .object(let event)? = entry["event"],
                  case .string(let type)? = event["type"], ["model", "provider_failure"].contains(type) else { return nil }
            return type
        }.first == "provider_failure"
        let tally = TurnStem.Tally(providerFailurePending: providerFailurePending)
        tally.counters = TurnEngineResult.LoopCounters(restoring: part.log)
        return TurnStem(surface: surface, userMessage: userMessage, sessionId: sessionId, toolSessionId: toolSessionId, runId: runId,
            llm: llm, tools: tools, progress: progress, onDelivery: onDelivery, cancelFlagPath: cancelFlagPath,
            providerAdmission: providerAdmission, startNs: startNs, turn: turn, work: work, call: call,
            partRounds: partRounds, toolCallCodec: toolCallCodec, turnBudget: turnBudget, turnWindowTokens: turnWindowTokens,
            prefixSink: work.prefixTelemetry, requestDispatched: requestDispatched,
            dataRoot: remPinsDataRoot, part: part,
            wire: TurnStem.Wire(opening: gathered),
            owed: TurnStem.Owed(commitInstructionDelivery: nil, commitPartsDelivery: nil,
                replayedArrivals: replayedArrivals, breathActs: []),
            voice: TurnStem.Voice(), tally: tally)
    }

    static func savedDispatch(_ row: HistoryChatMessage) throws
        -> (name: String, invocationID: String?, isError: Bool, record: TurnEngineResult.ToolDispatchRecord) {
        var metadata: [String: JSONValue] = [:]
        if case .object(let fields)? = row.extras, case .object(let saved)? = fields["metadata"] { metadata = saved }
        let name = if case .string(let saved)? = metadata["toolName"] { saved } else { "unknown" }
        let invocationID = metadata["toolInvocationId"]?.nonemptyString
        let result = TurnRunner.replayToolResult(in: metadata)
        let input: [String: JSONValue]
        if case .string(let raw)? = metadata["inputJSON"],
           case .object(let saved)? = try? JSONValue.parse(Data(raw.utf8)) { input = saved }
        else { input = [:] }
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

    func replayRestart(_ stem: TurnStem, _ restarted: TurnCheckpoint, inFlight: Bool) async throws {
        let rows = stem.work.resumedRows
        guard restarted.hiddenInput != nil || rows.contains(where: { $0.role == "user" }) else {
            throw ChatOrchestrationError.underlying("The resumed turn's saved user message is missing; repair its transcript.")
        }
        let receipts = rows.filter { SessionHistoryPromptRenderer.renderable($0)?.isTool == true }
        var replay: [LLMMessage] = []
        var invocationIDs: [String?] = []
        stem.tally.dispatches = try receipts.map { row in
            let saved = try Self.savedDispatch(row)
            invocationIDs.append(saved.invocationID)
            let id = saved.record.id ?? ""
            let providerName = stem.wire.providerTools.providerName(forInternalName: saved.name) ?? ProviderToolNameMap.providerName(for: saved.name)
            replay.append(try stem.toolCallCodec.replayedCall(id: id, name: providerName, input: saved.record.input))
            let result = Self.modelReceipt(saved.record.result, name: saved.name, input: saved.record.input)
            let body = try result.stringValue ?? result.serialize(pretty: false)
            replay.append(contentsOf: LocalToolImage.continuation([
                .toolResult(toolUseId: id, content: body, isError: saved.isError),
            ]))
            return saved.record
        }
        stem.tally.practiceNoted = stem.part.log.contains { row in
            let event = row.objectValue?["event"]?.objectValue
            return event?["type"] == .string("result") && event?["practice"]?.objectValue != nil
        }
        let routes = try Self.practiceRoutes(stem.tally.dispatches, repeated: stem.tally.repeated)
        stem.tally.practiceChecked.formUnion(routes.map(\.signature))
        for choice in restarted.replyChoices ?? [] {
            guard case .success(let file) = await SecurityCenter.fencedAttachment(
                choice.path, dataRoot: remPinsDataRoot ?? defaultDataRoot(), turn: stem.turn) else { continue }
            if choice.fromTurnImage {
                guard await ChatGeneratedImageArtifacts.matchesSavedReplyImage(file, selectedPath: choice.path) else { continue }
            }
            stem.turn.replyChoices?.choose(file.path, fromTurnImage: choice.fromTurnImage)
        }
        stem.voice.visibleText = restarted.keptProse
        stem.voice.retainedProse = restarted.keptProse
        stem.voice.workingCommentaryCharacters = min(max(0, restarted.workingCommentaryCharacters), stem.voice.retainedProse.count)
        let logged = stem.part.log.reduce(0) { count, row in
            guard let event = row.objectValue?["event"]?.objectValue else { return count }
            if event["type"] == .string("resumed"), case .int(let steps)? = event["steps"] { return max(count, Int(steps)) }
            guard event["type"] == .string("result"),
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
        let refusedInvocationIDs = Set<String>(zip(invocationIDs, records).compactMap { id, record in
            PersistedToolReceipt.isNerveRefusal(record.result) ? id : nil
        })
        let unsettledHolds = stem.part.heldStarts.compactMap { call -> (call: ParsedToolCall, invocationID: String, words: String)? in
            guard let words = call.held, let id = call.invocationID, !refusedInvocationIDs.contains(id) else { return nil }
            return (ParsedToolCall(id: call.id ?? "", name: call.name, input: call.input), id, words)
        }
        var remaining = Array(records.indices.dropFirst(logged))
        var uncertain: [TurnProgram.StartedCall] = []
        var unknownReceipt: Int?
        for var call in stem.part.uncertain.reversed() {
            if call.held != nil, call.invocationID != nil { continue }
            if AppToolExecutor.isTurnPlanCall(call.name, input: .object(call.input)) { continue }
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
                        && Self.landedEffect(result) == nil) else { continue }
                if reply.effects == .unknown && Self.landedEffect(result) == nil { unknownReceipt = match + 1 }
                call.invocationID = invocationIDs[match]
            }
            uncertain.append(call)
        }
        let catalog = try? await AppActions.inventory(dataRoot: stem.turn.dataRoot, turn: stem.turn)
        let names = TurnObservation.ActionNames(actions: catalog?.actions ?? [])
        let landedNames = records.compactMap { record -> String? in
            guard Self.landedEffect(record.result) != nil else { return nil }
            guard record.name == "app" else { return names.tool(record.name) }
            if let action = record.input["action"] { return names.action(action.stringValue) }
            if record.input["script"] != nil, let calls = record.result.objectValue?["calls"]?.arrayValue {
                let landed = calls.compactMap { call -> String? in
                    guard Self.landedEffect(call) != nil else { return nil }
                    return names.action(call.objectValue?["call"]?.stringValue)
                }
                if !landed.isEmpty { return landed.joined(separator: " + ") }
            }
            let actions = record.input["actions"]?.arrayValue ?? []
            let steps = (record.result.objectValue?["receipts"]?.arrayValue ?? []).compactMap { receipt -> String? in
                guard Self.landedEffect(receipt) != nil, case .int(let step)? = receipt.objectValue?["step"],
                      actions.indices.contains(Int(step) - 1) else { return nil }
                guard let action = actions[Int(step) - 1].objectValue?["action"] else { return nil }
                return names.action(action.stringValue)
            }
            if !steps.isEmpty { return steps.joined(separator: " + ") }
            return names.tool(record.ranCall.tool)
        }
        uncertain.reverse()
        let started = await TurnObservation.interruptions(uncertain, names: names, turn: stem.turn)
        let runningLanded = !stem.part.uncertain.isEmpty && uncertain.isEmpty
        stem.wire.conversation.append(contentsOf: replay)
        if !unsettledHolds.isEmpty {
            try await capture(stem, turn: stem.turn, work: stem.work)
            _ = try await runToolDispatchRound(
                providerCalls: unsettledHolds.map(\.call), invocationIDs: unsettledHolds.map(\.invocationID), holds: unsettledHolds.map(\.words),
                iterationRawText: "", ctx: stem.wire.ctx, surface: stem.surface, sessionId: stem.toolSessionId ?? stem.sessionId,
                arrivalSessionId: nil, tools: stem.tools, progress: stem.progress, conversation: &stem.wire.conversation,
                dispatches: &stem.tally.dispatches, providerTools: stem.wire.providerTools, cancelFlagPath: stem.cancelFlagPath,
                toolCallCodec: stem.toolCallCodec, turn: stem.turn, work: stem.work)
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
        let resumed = TurnObservation.Kind.restarted(stepsDone: settled,
            unknownStep: restarted.runningStep == nil || runningLanded ? unknownReceipt : settled + 1,
            landed: landedNames, started: started)
        TurnObservation.apply(resumed, kept: restarted.keptProse, to: &stem.wire.conversation, surface: stem.surface, turn: stem.turn)
        if TurnObservation.correctedDraft(in: stem.part.log) {
            Self.appendStructuredUserNudge("This turn already dropped an oversized draft. Keep each new tool input under \(ModelRoundKernel.DraftLimit.bytes) bytes.",
                                           to: &stem.wire.conversation)
        }
        for reading in try stem.part.arrivalReadings() { ConversationPrefixSeeding.appendUser(reading, to: &stem.wire.conversation) }
        if !stem.voice.visibleText.isEmpty { await live(stem, stem.voice.visibleText) }
        if !stem.part.answered.isEmpty { await live(stem, stem.part.answered) }
        if !stem.owed.replayedArrivals.isEmpty { stem.voice.spoken = false; stem.voice.arrivalMark = stem.voice.visibleText.count }
        if inFlight {
            var event: [String: JSONValue] = ["type": .string("resumed"),
                "text": .string(TurnObservation.text(resumed)), "steps": .int(Int64(settled))]
            event["effect"] = Self.landedEffect(.object(["receipts": .array(stem.tally.dispatches.map(\.result))])).map(JSONValue.string)
            try await stem.part.deliver([.object(event)], turn: stem.turn)
        }
    }

    func commitDelivery(_ stem: TurnStem, round: ModelRound? = nil) async throws {
        if !stem.owed.familiarOwed.isEmpty, let root = remPinsDataRoot {
            let lines = stem.owed.familiarOwed
            stem.owed.familiarOwed = []
            do { try FamiliarLines.firstMet(lines, dataRoot: root) }
            catch { familiarityFailure(error, root: root, turn: stem.turn) }
        }
        if stem.tally.providerCallCount > 0 {
            if let round, let reading = round.elsewhere {
                stem.owed.agentNow = reading
                round.elsewhere = nil
            }
            if let round, !round.workShown.isEmpty {
                stem.turn[AgentScreen.WorkDelivery.self]?.commit(round.workShown, root: stem.turn.dataRoot)
                round.workShown.removeAll()
            }
            if let round, !round.deliveredReminders.isEmpty {
                let delivered = round.deliveredReminders
                round.deliveredReminders.removeAll()
                for reminder in delivered { await reminder.owner.recordSelectionDelivery(reminder.ids) }
            }
            if let round, !round.associationPageReceipts.isEmpty {
                let delivered = round.associationPageReceipts
                round.associationPageReceipts.removeAll()
                await stem.wire.resolvedTurnContext.fluidContextTurn?.recordAssociationDelivery(delivered)
            }
            if let acknowledge = stem.owed.commitPartsDelivery {
                stem.owed.commitPartsDelivery = nil
                acknowledge(Self.deliveredInput(stem.wire.resolvedTurnContext))
            }
            try await stem.owed.commitInstructionDelivery?()
            stem.owed.commitInstructionDelivery = nil
            if stem.owed.contextDeliveryOwed {
                stem.owed.contextDeliveryOwed = false
                await stem.wire.bookkeeping.value
                let opened = stem.wire.resolvedTurnContext
                let input = Self.deliveredInput(opened)
                stem.owed.cognitiveContextDelivered = opened.cognitiveRuntimeContext.map { input.contains($0) } == true
                stem.owed.agentNow = opened.agentNow?.delivered(in: input)
                stem.owed.actsThrough = opened.recentActsRead?.delivered(in: input).at
                await opened.fluidContextTurn?.recordDelivery(standing: opened.systemSegments?.stable ?? "")
                await stem.onDelivery?()
                creditDeliveredMemories(stem.wire.resolvedTurnContext)
                await announceDeliveredArrivals(in: stem.wire.resolvedTurnContext, sessionID: stem.sessionId)
                let lifeShown = stem.wire.resolvedTurnContext.lifeShown
                if !lifeShown.isEmpty, let sessionId = stem.sessionId, let runId = stem.runId {
                    do {
                        try await SentTurnContext.recordLifeShown(lifeShown, sessionID: sessionId, runID: runId,
                            userMessageID: stem.replacementUserMessageID, dataRoot: stem.dataRoot)
                    } catch {
                        TurnTraceBus.fireFromContext(kind: "context.episodic", sessionId: sessionId, payload: .object([
                            "status": .string("delivery_unrecorded"), "cause": .string(error.localizedDescription)]), turn: stem.turn)
                    }
                }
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
    }
}
