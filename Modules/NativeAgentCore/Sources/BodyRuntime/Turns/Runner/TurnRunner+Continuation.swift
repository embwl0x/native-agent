import Foundation
import MindCore
import NativeAgentCore
import PersistenceCore
import DeskCore
import SenseCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `TurnRunner+Continuation.swift` | Recover saved replies and reconstruct checked continuation input |

extension TurnRunner {
    public static func retainRequestedResult(dataRoot: URL, sessionId: String, runId: String, deliveryId: String) async throws {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionId) == sessionId else { throw CocoaError(.fileReadInvalidFileName) }
        let path = dataRoot.appendingPathComponent("chat/messages/\(sessionId).jsonl")
        try await DurableFiles.withFileLock(path) {
            let read = try await DurableFiles.readJSONLReporting(path)
            guard read.report.malformedLineCount == 0, !read.report.trailingPartialLine,
                  read.rows.allSatisfy({ if case .object = $0 { return true }; return false }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var rows = read.rows
            guard let index = rows.lastIndex(where: { row in
                guard case .object(let fields) = row, fields["role"] == .string("assistant"),
                      case .object(let metadata)? = fields["metadata"] else { return false }
                return fields["runId"] == .string(runId) || metadata["answerFor"] == .string(deliveryId)
            }), case .object(var fields) = rows[index], case .object(var metadata)? = fields["metadata"],
                case .string(let savedRun)? = fields["runId"] else { throw CocoaError(.fileReadCorruptFile) }
            guard metadata["resultDelivery"] == nil else { return }
            metadata["resultDelivery"] = .object(["eventId": .string(deliveryId), "state": .string("pending"),
                "sessionId": .string(sessionId), "runId": .string(savedRun)])
            fields["metadata"] = .object(metadata)
            rows[index] = .object(fields)
            try ContactThread.replace(rows, to: path)
        }
    }

    @concurrent public static func settleReplyCheckpoint(dataRoot: URL, sessionId: String, runId: String, verdict: String,
                                                         route: String? = nil) async throws {
        let found = try replyCheckpoints(dataRoot: dataRoot, sessionId: sessionId, runId: runId)
        var held = !found.damaged.isEmpty
        for checkpoint in found.matching {
            guard checkpoint.deliveryPending, route == nil || checkpoint.replyRoute["surface"]?.stringValue == route else {
                held = true
                continue
            }
            if let key = checkpoint.owedDelivery(status: "completed")?.key {
                guard let settle = deliverySettlement(verdict, key: key) else { held = true; continue }
                try await ExperienceStore.at(dataRoot).append([settle], to: Experience.answer(run: runId), durable: true)
            }
            try checkpoint.remove(dataRoot: dataRoot)
        }
        guard let route, !held else { return }
        let store = ExperienceStore.at(dataRoot), id = Experience.answer(run: runId), key = "deliver:" + route
        guard let answer = try await store.experience(id), answer.addressedTo.contains("conversation:" + sessionId),
              answer.owes[key]?.phase.isSettled == false, let settle = deliverySettlement(verdict, key: key) else { return }
        try await store.append([settle], to: id, durable: true)
    }

    private static func deliverySettlement(_ verdict: String, key: String) -> ExperienceStore.Change? {
        switch verdict {
        case "completed": .obligation(key: key, phase: .accepted)
        case "failed_before_answer": .letGo(key: key, reason: .failed)
        case "sent_unconfirmed", "let_go": .letGo(key: key, reason: .abandoned)
        default: nil
        }
    }

    public static func hasReplyCheckpoint(dataRoot: URL, sessionId: String, runId: String) throws -> Bool {
        let found = try replyCheckpoints(dataRoot: dataRoot, sessionId: sessionId, runId: runId)
        return !found.matching.isEmpty || !found.damaged.isEmpty
    }

    public static func hasResumableReplyCheckpoint(dataRoot: URL, sessionId: String, runId: String) throws -> Bool {
        try !replyCheckpoints(dataRoot: dataRoot, sessionId: sessionId, runId: runId).matching.isEmpty
    }

    static func replyCheckpoints(dataRoot: URL, sessionId: String, runId: String) throws
        -> (matching: [TurnCheckpoint], damaged: [String]) {
        var found: (matching: [TurnCheckpoint], damaged: [String]) = ([], [])
        for turnId in try TurnCheckpoint.turnIds(dataRoot: dataRoot, sessionId: sessionId) {
            do {
                if let checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: turnId),
                   checkpoint.stoppedReason == nil, checkpoint.runId == runId { found.matching.append(checkpoint) }
            } catch {
                found.damaged.append(turnId)
                nativeLog("Turn checkpoint %@ is unreadable and may be run %@; its answer stays owed: %@",
                          turnId, runId, error.localizedDescription)
            }
        }
        return found
    }

    public static func silentTurn(dataRoot: URL, sessionId: String?, runId: String, turnId: String? = nil) throws -> String? {
        let store = ExperienceStore.at(dataRoot)
        guard let answer = try store.recordedExperience(Experience.answer(run: runId)),
              let silence = answer.evidence.first(where: { $0.source == "silence" }),
              turnId == nil || silence.id == turnId else { return nil }
        if let sessionId, !answer.evidence.contains(.init(source: "conversation", id: sessionId)) { return nil }
        guard answer.kind == .answer, answer.outcome?.domain == "turn", answer.outcome?.status == "completed",
              answer.face == nil, answer.addressedTo.isEmpty, answer.owes.isEmpty,
              let heardID = answer.cause.first, let heard = try store.recordedExperience(heardID),
              heard.owes["answer"]?.phase == .accepted, heard.owes["answer"]?.evidence == silence else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return silence.id
    }

    @concurrent public static func savedReply(dataRoot: URL, sessionId: String, runId: String?, turnId: String? = nil,
                                  deliveryId: String? = nil, requestDigest: String? = nil) async throws -> ChatResponse? {
        try await savedReplyEvidence(dataRoot: dataRoot, sessionId: sessionId, runId: runId, turnId: turnId,
            deliveryId: deliveryId, requestDigest: requestDigest)?.delivery
    }

    @concurrent static func savedTranscriptReply(dataRoot: URL, sessionId: String, runId: String) async throws -> ChatResponse? {
        try await savedReplyEvidence(dataRoot: dataRoot, sessionId: sessionId, runId: runId, turnId: nil)?.transcript
    }

    static let outboundReplyKey = "outboundReply"
    static let outboundWorkingCommentaryKey = "outboundWorkingCommentaryChars"

    static func savedOutboundReply(in metadata: [String: JSONValue]) throws -> String? {
        guard let value = metadata[outboundReplyKey] else { return nil }
        guard case .string(let text) = value else { throw CocoaError(.fileReadCorruptFile) }
        return text
    }

    @concurrent private static func savedReplyEvidence(dataRoot: URL, sessionId: String, runId: String?, turnId: String?,
        deliveryId: String? = nil, requestDigest: String? = nil
    ) async throws -> (delivery: ChatResponse, transcript: ChatResponse, repliedAt: Date?, careMomentOwed: Bool)? {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionId) == sessionId else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let path = dataRoot.appendingPathComponent("chat/messages/\(sessionId).jsonl")
        let read = try await DurableFiles.withFileLock(path) { try await DurableFiles.readJSONLReporting(path) }
        guard read.report.malformedLineCount == 0, !read.report.trailingPartialLine,
              read.rows.allSatisfy({ if case .object = $0 { return true }; return false }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let rows = read.rows
        let needsBinding = runId == nil
        guard let runId = try runId ?? deliveryId.flatMap({
            try CodexCompletionTranscriptEvidence.recoverRunId(from: rows, deliveryId: $0,
                requestDigest: requestDigest, sessionId: sessionId)
        }) else { return nil }
        for row in rows.reversed() {
            guard case .object(let fields) = row, fields["role"] == .string("assistant"),
                  fields["runId"] == .string(runId), fields["sessionId"] == .string(sessionId),
                  case .object(let metadata)? = fields["metadata"],
                  case .string(let content)? = fields["content"] else { continue }
            if needsBinding, metadata["codexCompletion"] == nil { continue }
            if turnId == nil, !runId.isEmpty, fields["id"] == .string(runId), metadata["answerFor"] == .string(runId) {
                let attachments = try CodexCompletionTranscriptEvidence.decodeAttachments(metadata["attachments"])
                try CodexCompletionTranscriptEvidence.validateBinding(metadata, sessionId: sessionId, runId: runId,
                    content: content, attachments: attachments, deliveryId: deliveryId, requestDigest: requestDigest)
                let response = ChatResponse(runId: runId, model: "explicit-assistant-reply", output: content, sessionId: sessionId,
                    attachments: attachments, terminalState: .completed)
                return (response, response, nil, false)
            }
            guard let raw = metadata["outcomeObservation"], let outcome = ResponseOutcomeObservationV2(jsonValue: raw),
                  outcome.sessionID == sessionId, fields["id"] == .string(outcome.messageID),
                  metadata["turnTraceId"] == .string(outcome.turnID),
                  turnId == nil || outcome.turnID == turnId,
                  let state = try MacChatTurnTranscriptProofReader.terminalState(in: metadata),
                  outcome.providerModel != nil || (state == .stopped && outcome.responsePersistence == "cancelled") else { continue }
            let attachments = try CodexCompletionTranscriptEvidence.decodeAttachments(metadata["attachments"])
            try CodexCompletionTranscriptEvidence.validateBinding(metadata, sessionId: sessionId, runId: runId,
                content: content, attachments: attachments, deliveryId: deliveryId, requestDigest: requestDigest)
            let outboundReply = try savedOutboundReply(in: metadata)
            var response = ChatResponse(runId: runId, model: outcome.providerModel ?? "", reasoningEffort: outcome.reasoningEffort,
                output: content, sessionId: sessionId, attachments: attachments, terminalState: state)
            if case .int(let count)? = metadata["workingCommentaryChars"] { response.workingCommentaryCharacters = Int(count) }
            if state != .completed {
                response.runtimeStatus = state == .waiting ? "waiting on you" : state.rawValue
                if case .string(let failure)? = metadata["error"] { response.statusDetail = failure }
            }
            var delivery = response
            if let outboundReply { delivery.output = outboundReply }
            if let boundary = metadata[outboundWorkingCommentaryKey] {
                guard let outboundReply, let count = boundary.exactIntegerValue, count > 0, count <= outboundReply.count else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                delivery.workingCommentaryCharacters = count
            }
            let answerRef = Self.transcriptRef(sessionId, outcome.messageID)
            let heardID = TurnEnvelope.fromPersistedMetadata(metadata["envelope"])?.answerExperienceID ?? outcome.turnID
            var recordedTurn = Turn(dataRoot: dataRoot, id: outcome.turnID, run: runId, session: sessionId)
            recordedTurn.envelope = TurnEnvelope.fromPersistedMetadata(metadata["envelope"])
                ?? fields["source"]?.stringValue.map { TurnEnvelope(surface: ChatThreadKind.surface(transcriptSource: $0)) }
            if let origin = metadata["origin"] {
                recordedTurn.origin = try JSONDecoder().decode(ChatMessageOrigin.self, from: JSONEncoder().encode(origin))
            }
            let line = ContactThread.Line(fields)
            let sources = line.steeredBy + (metadata["untrusted_sources"]?.arrayValue?.compactMap(\.stringValue) ?? ["unrecorded"])
                + (line.contact ? [line.stamp.source ?? "another agent"] : [])
            await Self.recordAnswer(runID: runId, heardID: heardID, evidence: answerRef, state: state,
                dataRoot: dataRoot, words: content, attachments: response.attachments ?? [],
                steeredBy: line.provenanceFailure == nil ? recordedTurn.steeringStamp(sources: sources) : ["unrecorded"],
                conversation: (sessionId, outcome.turnID), lifeReading: try metadata["lifeReading"]?.decoded(as: Experience.LifeReading.self))
            await RepairOwed.settle(dataRoot, operation: "session.delivery:" + sessionId + ":" + runId, evidence: answerRef).value
            let repliedAt = fields["createdAt"]?.stringValue.flatMap { NativeTimestampFormat.parseISO8601FractionalFirst($0) }
            return (delivery, response, repliedAt, metadata["careMomentOwed"] == .bool(true))
        }
        if let silence = try silentTurn(dataRoot: dataRoot, sessionId: sessionId, runId: runId, turnId: turnId) {
            await RepairOwed.settle(dataRoot, operation: "session.delivery:" + sessionId + ":" + runId,
                                   evidence: Experience.Ref(source: "silence", id: silence)).value
            let response = ChatResponse(runId: runId, model: "", output: "", sessionId: sessionId, terminalState: .completed)
            return (response, response, nil, false)
        }
        return nil
    }

    func saveStoppedCheckpointReply(_ checkpoint: TurnCheckpoint) async throws {
        let sessionId = checkpoint.sessionId
        let runId = checkpoint.runId
        if let saved = try await Self.savedReplyEvidence(dataRoot: dataRoot, sessionId: sessionId, runId: runId, turnId: checkpoint.turnId) {
            guard checkpoint.canRetire(savedReply: saved.transcript.output) else {
                throw ChatOrchestrationError.underlying("The saved reply does not confirm the stopped checkpoint's partial reply.")
            }
            return
        }
        var turn = Turn(dataRoot: dataRoot, id: checkpoint.turnId, run: runId, session: sessionId)
        turn.envelope = TurnEnvelope.fromPersistedMetadata(.object(checkpoint.envelope))
        turn.peerSteering = PeerDataTaint(dataRoot: dataRoot, restoring: checkpoint.peerSources ?? ["unrecorded"],
            elevated: checkpoint.answeredPeers ?? [])
        if let origin = checkpoint.hiddenInput?.origin {
            turn.origin = try JSONDecoder().decode(ChatMessageOrigin.self, from: origin.serializedData(pretty: false))
        }
        let saved = try await persistPartialIfNeeded(sessionId: sessionId, runId: runId, text: checkpoint.keptProse,
            cancelled: true, source: ChatThreadKind.transcriptSource(surface: checkpoint.surface),
            replyRowID: nil, onNotice: { _, _ in }, turn: turn)
        guard checkpoint.canRetire(savedReply: saved) else {
            throw ChatOrchestrationError.underlying("The stopped checkpoint's partial reply could not be saved.")
        }
    }

    func settleTurnCheckpoint(
        _ terminal: TurnTraceEvent, sessionId: String, runId: String, replySettlement: Result<String?, any Error>,
        turn: Turn, response: ChatResponse?
    ) async throws {
        let replySaved: Bool
        if case .success = replySettlement { replySaved = true } else { replySaved = false }
        let savedReply = try? replySettlement.get()
        if !replySaved {
            try await turnTraceBus.deliverDurably(terminal)
            guard sessionId == Attention.stream else { return }
        }
        let silent = terminal.payload.objectValue?["silence"] == .string(terminal.turnId)
        var checkpoint = try TurnCheckpoint.read(dataRoot: dataRoot, sessionId: sessionId, turnId: terminal.turnId)
        if checkpoint?.runId != runId { checkpoint = nil }
        let deliveryPending = replySaved && terminal.isReplyTerminal && checkpoint?.hasRedeliveryOwner == true && !silent
        if deliveryPending {
            checkpoint?.deliveryPending = true
            try checkpoint?.write(dataRoot: dataRoot)
        }
        if replySaved, terminal.isReplyTerminal, !silent {
            do { try await TurnContinuationRuntime.retainMirrorIntent(sessionId: sessionId, runId: runId, dataRoot: dataRoot) }
            catch { nativeLog("Reply mirror remains owed: %@", error.localizedDescription) }
        }
        var record = terminal
        if replySaved, !terminal.isReplyTerminal, let checkpoint, !checkpoint.keptProse.isEmpty,
           checkpoint.canRetire(savedReply: savedReply) {
            record = terminal.confirmingCheckpointProse()
        }
        if replySaved { try await turnTraceBus.deliverDurably(record) }
        let reader = turn.with(\.session, sessionId)
        if sessionId == Attention.stream {
            guard let state = record.terminalState else { throw CocoaError(.fileReadCorruptFile) }
            try await MindStream.finishThoughts(readBy: reader, checkpoint: checkpoint, ending: .init(state: state, reply: response),
                cognition: (cognitiveRuntime as? MindLifetime)?.runtime)
        }
        if replySaved, let checkpoint, !deliveryPending, checkpoint.canRetire(confirmingProse: record.confirmsCheckpointProse) {
            do { try checkpoint.remove(dataRoot: dataRoot) }
            catch where terminal.kind == "turn.cancelled" {
                nativeLog("Turn cancellation is saved; checkpoint cleanup remains owed: %@", error.localizedDescription)
            }
        }
    }

    func resumeTurn(_ checkpoint: TurnCheckpoint, request: TurnRequest,
                    progress: TurnEventSink? = nil, turn: Turn, work: ChatTurnWork) async throws -> ChatResponse? {
        guard try DataRootLife.isCurrent(checkpoint.lifeID, in: dataRoot) else { throw CancellationError() }
        let history = try await history.messagesWithStats(forSessionId: checkpoint.sessionId, strictEvidence: true)
        guard history.stats.malformedRowCount == 0, history.stats.invalidShapeRowCount == 0 else {
            throw ChatOrchestrationError.underlying("Repair this turn's transcript before resuming it.")
        }
        let rows = history.messages.filter { SessionHistoryPromptRenderer.renderable($0)?.runId == checkpoint.runId }
        let careWakes = try checkpoint.careWakes.map {
            try JSONDecoder().decode([CognitiveCareWake].self, from: $0.serializedData(pretty: false))
        }
        var restoredTurn = turn
        restoredTurn.fileAccess = checkpoint.fileAccess
        if let ceiling = checkpoint.fileAccessCeiling { restoredTurn.fileAccessCeiling = ceiling }
        let sources = rows.flatMap { row -> [String] in
            guard case .object(let fields)? = row.extras, case .object(let metadata)? = fields["metadata"],
                  case .array(let saved)? = metadata["untrusted_sources"] else { return [] }
            return saved.compactMap { if case .string(let source) = $0, !PeerDataTaint.routeLabels.contains(source) { return source }; return nil }
        }
        let admitted = PeerDataTaint.carried(turn: turn, surface: request.surface)
        let restoring = (checkpoint.peerSources ?? []) + (checkpoint.answeredPeers ?? []) + sources + admitted.sources
        let elevated = (checkpoint.answeredPeers ?? []) + admitted.elevated
        let taint = PeerDataTaint(dataRoot: turn.dataRoot, restoring: restoring, elevated: elevated)
        if let saved = try await Self.savedReplyEvidence(dataRoot: dataRoot, sessionId: checkpoint.sessionId,
                                                         runId: checkpoint.runId, turnId: checkpoint.turnId) {
            let response = saved.delivery
            let transcriptText = saved.transcript.output
            let state = response.terminalState ?? .completed
            let reason: TurnEngineResult.TerminalReason = state == .completed ? .replyCompleted
                : state == .waiting ? .interactionRequired : state == .failed ? .executionFailed
                : state == .stopped ? .cancelled : .incomplete
            let counters = TurnEngineResult.LoopCounters(restoring: checkpoint.log ?? [])
            let terminal = TurnTraceEvent(turnId: checkpoint.turnId, kind: "turn.terminal",
                sessionId: checkpoint.sessionId, surface: checkpoint.surface, payload: .object([
                    "schema": .string("metacognition.observed.v1"), "status": .string(state.rawValue),
                    "terminalReason": .string(reason.rawValue), "observedBy": .string("checkpoint_recovery"),
                    "emptyReplyRoundCount": .int(Int64(counters.emptyReplyRoundCount)),
                    "silence": response.isSilentCompletion ? .string(checkpoint.turnId) : .null]), turn: turn)
            try await settle { [self, restoredTurn] in
                if saved.careMomentOwed, checkpoint.sessionId == Happening.stream, let careWakes, !careWakes.isEmpty,
                   !transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    guard let origin = try Self.afterTurnOrigin(in: history.messages.compactMap(\.extras),
                        sessionId: checkpoint.sessionId, runId: checkpoint.runId) else {
                        throw ChatOrchestrationError.underlying("The saved care reply's opening row is missing; repair its transcript.")
                    }
                    let careTurn = restoredTurn.with(\.peerSteering, taint).with(\.afterTurnOrigin, origin).with(\.careWakes, careWakes)
                    try await engine.recordRecoveredCareReply(userMessage: checkpoint.userMessage, assistantMessage: transcriptText,
                        sessionId: checkpoint.sessionId, surface: checkpoint.surface, repliedAt: saved.repliedAt, turn: careTurn, work: work)
                }
                var reader = restoredTurn.with(\.peerSteering, taint)
                if checkpoint.sessionId == Attention.stream {
                    let reads = rows.filter { SessionHistoryPromptRenderer.renderable($0)?.isTool == true }
                        .compactMap { try? TurnEngine.savedDispatch($0).record }
                    let origin = try? Self.afterTurnOrigin(in: history.messages.compactMap(\.extras),
                        sessionId: checkpoint.sessionId, runId: checkpoint.runId)
                    let observation = ToolLoopTraceObservation()
                    observation.record(counters, dispatches: reads, reply: transcriptText)
                    reader = reader.with(\.observation, observation).with(\.careWakes, careWakes ?? []).with(\.afterTurnOrigin, origin)
                }
                try await settleTurnCheckpoint(terminal, sessionId: checkpoint.sessionId, runId: checkpoint.runId,
                    replySettlement: .success(transcriptText), turn: reader, response: saved.delivery)
            }
            return response
        }
        let evidence = try await TurnTracePersistLane(dataRootOverride: dataRoot)
            .terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: checkpoint.acceptedAt)
        let attentionOwed = try Attention.requiresSettlement(checkpoint, dataRoot: dataRoot)
        if attentionOwed, !evidence.hasReplyTerminal, let state = evidence.state, state == .stopped || state == .failed {
            let reader = restoredTurn.with(\.peerSteering, taint)
            try await settle { [self] in
                try await MindStream.finishThoughts(readBy: reader, checkpoint: checkpoint, ending: .init(state: state),
                    cognition: (cognitiveRuntime as? MindLifetime)?.runtime)
                guard checkpoint.canRetire(confirmingProse: evidence.confirmsCheckpointProse) else {
                    throw ChatOrchestrationError.underlying("The terminal does not confirm the checkpoint's retained prose.")
                }
                try checkpoint.remove(dataRoot: dataRoot)
            }
            return nil
        }
        guard !evidence.hasTerminal else {
            throw ChatOrchestrationError.underlying("This turn is already terminal and its saved reply is unavailable.")
        }
        if let delivered = checkpoint.attentionDeliveries, !delivered.isEmpty {
            let reader = restoredTurn.with(\.peerSteering, taint)
            try await settle { try await MindStream.finishConfirmedArrivals(delivered, session: checkpoint.sessionId, reader: reader) }
        }
        restoredTurn = try await MindStream.restoreThought(checkpoint, turn: restoredTurn)
        let resumed = PeerDataTaint(dataRoot: turn.dataRoot,
            restoring: restoring + (restoredTurn[MindStream.ThoughtRun.self]?.steering ?? []), elevated: elevated)
        var request = request
        if let id = checkpoint.replacementAssistantMessageID { restoredTurn.rows.replacementAssistantMessageID = id }
        request.careWakes = careWakes
        let joinedRuns = Set((checkpoint.log ?? []).compactMap { $0.objectValue?["arrival"]?.objectValue?["run"]?.stringValue })
        if let id = checkpoint.replacementUserMessageID {
            try SessionHistoryTail.requireQuestion(id, in: history.messages)
            restoredTurn.rows.replacementUserMessageID = id
        } else if let boundary = history.messages.first(where: { row in
            guard row.role == "user", let run = row.extras?.objectValue?["runId"]?.stringValue else { return false }
            return run == checkpoint.runId || joinedRuns.contains(run)
        }) {
            guard let id = boundary.extras?.objectValue?["id"]?.stringValue else {
                throw ChatOrchestrationError.underlying("The resumed turn's history boundary has no row identity; repair its transcript.")
            }
            restoredTurn.rows.replacementUserMessageID = id
        }
        if let input = checkpoint.hiddenInput {
            request.message = checkpoint.userMessage
            request.suppressUserAppend = checkpoint.attentionBatchID == nil || rows.contains { $0.role == "user" }
            request.persona = input.persona
            request.attribution = input.attribution
            request.origin = .some(try input.origin.map {
                try JSONDecoder().decode(ChatMessageOrigin.self, from: $0.serializedData(pretty: false))
            })
            request.attachments = input.attachments
            request.codexCompletion = .some(try input.completion.map {
                try JSONDecoder().decode(CodexCompletionTranscriptBinding.self, from: $0.serializedData(pretty: false))
            })
            request.queryUserMessage = .some(input.queryUserMessage)
            request.threadKind = input.threadKind
            request.ownedSessionID = input.ownedSessionID
            request.verifiedSessionID = .some(input.verifiedSessionID)
            restoredTurn.rows.hiddenInput = input
            restoredTurn.rows.questionRunID = input.questionRunID
        } else {
            guard let user = rows.first(where: { $0.role == "user" }) else {
                throw ChatOrchestrationError.underlying("The resumed turn's saved user message is missing; repair its transcript.")
            }
            guard case .object(let fields)? = user.extras, case .object(let metadata)? = fields["metadata"] else {
                throw ChatOrchestrationError.underlying("The resumed turn's input metadata is missing; repair its transcript.")
            }
            request.attribution = .recorded(in: metadata)
            if let savedQuery = metadata["queryUserMessage"] {
                guard case .string(let query) = savedQuery else {
                    throw ChatOrchestrationError.underlying("The resumed turn's relevance query is unreadable. Repair its transcript.")
                }
                request.queryUserMessage = .some(query)
            }
            if case .string(let persona)? = metadata["persona"] { request.persona = persona }
            request.origin = try metadata["origin"].map {
                try JSONDecoder().decode(ChatMessageOrigin.self, from: $0.serializedData(pretty: false))
            }
            request.attachments = try CodexCompletionTranscriptEvidence.savedAttachments(metadata["attachments"])
        }
        if case .some(.some(var origin)) = request.origin, let elevated = origin.elevatedPeerSources {
            origin.peerSources = Array(Set((origin.peerSources ?? []) + elevated)).sorted()
            origin.elevatedPeerSources = nil
            request.origin = .some(origin)
        }
        let turn = restoredTurn
        var record = checkpoint
        try await work.journal?.resume()
        return try await holding(turn.with(\.peerSteering, resumed)) { turn in
        record.peerSources = resumed.checkpointSources
        record.answeredPeers = resumed.elevatedSources
        return try await TurnTraceContext.$turnId.withValue(record.turnId) {
        try await holding(turn.with(\.resumingCheckpoint, record)) { turn in
        try await holding(work.with(\.resumedRows, rows)) { work in
            if let bot = turn.standingBot {
                return try await holding(request.turn(dataRoot: turn.dataRoot, id: record.turnId, parent: turn).with(\.resumingCheckpoint, record)) { turn in
                    try await chat(message: request.message, sessionId: checkpoint.sessionId,
                        choice: turn.providerChoice, tokenLimit: bot.budget.tokens, surface: request.surface,
                        fileAccess: request.fileAccess, suppressUserAppend: true, mechanicalRow: .botReceipt,
                        progress: progress, turn: turn, work: work)
                }
            }
            return try await chat(message: request.message, sessionId: request.sessionID, model: request.model,
                reasoningEffort: request.reasoningEffort, fileAccess: request.fileAccess,
                attachments: request.attachments, persona: request.persona, surface: request.surface,
                suppressUserAppend: request.suppressUserAppend, progress: progress,
                turn: request.turn(dataRoot: turn.dataRoot, id: record.turnId, parent: turn), serviceTier: request.serviceTier ?? nil, work: work)
        }
        }
        }
        }
    }
}
