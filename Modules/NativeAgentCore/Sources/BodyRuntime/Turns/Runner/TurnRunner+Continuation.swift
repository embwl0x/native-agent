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
        let path = DataRootPaths.liveTranscript(sessionId, in: dataRoot)
        let eventID = "requested-result:" + deliveryId
        try await DurableFiles.withFileLock(path) {
            let read = try await StandingTranscripts.saved(at: path)
            guard let answer = read.rows.last(where: {
                $0.role == "assistant" && ($0.savedRunID == runId || [.string(deliveryId), .string(eventID)].contains($0.facts["answerFor"]))
            }), let savedRun = answer.savedRunID, case .object(let metadata)? = try answer.opened()["metadata"] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard metadata["resultDelivery"] == nil else { return }
            try await read.note(over: answer) { fields in
                fields["metadata"] = .object(metadata.merging(["resultDelivery": .object(["eventId": .string(eventID), "state": .string("pending"),
                    "sessionId": .string(sessionId), "runId": .string(savedRun)])]) { $1 })
            }
        }
    }

    @concurrent public static func settleReplyCheckpoint(dataRoot: URL, sessionId: String, runId: String, verdict: String,
                                                         route: String? = nil) async throws {
        try await ExperienceStore.beforeDelivery(dataRoot, answer: Experience.answer(run: runId))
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

    private typealias ReplyEvidence = (delivery: ChatResponse, transcript: ChatResponse, repliedAt: Date?, careMomentOwed: Bool,
                                      reason: TurnEngineResult.TerminalReason?)

    @concurrent private static func savedReplyEvidence(dataRoot: URL, sessionId: String, runId: String?, turnId: String?,
        deliveryId: String? = nil, requestDigest: String? = nil
    ) async throws -> ReplyEvidence? {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionId) == sessionId else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let path = DataRootPaths.liveTranscript(sessionId, in: dataRoot)
        let read = try await DurableFiles.withFileLock(path) { try await StandingTranscripts.saved(at: path) }
        let rows = read.rows
        let needsBinding = runId == nil
        guard let runId = try runId ?? deliveryId.flatMap({
            try CodexCompletionTranscriptEvidence.recoverRunId(from: rows, deliveryId: $0,
                requestDigest: requestDigest, sessionId: sessionId)
        }) else { return nil }
        let returned = deliveryId.map { JSONValue.string("requested-result:" + $0) }
        for row in rows.reversed() where row.role == "assistant" && row.row.savedSession == sessionId
            && (row.savedRunID == runId || returned != nil && row.facts["answerFor"] == returned) {
            let fields = try row.opened()
            guard case .object(let metadata)? = fields["metadata"],
                  case .string(let content)? = fields["content"] else { continue }
            if needsBinding, metadata["codexCompletion"] == nil { continue }
            if turnId == nil, !runId.isEmpty, fields["id"] == .string(runId) && metadata["answerFor"] == .string(runId)
                || returned != nil && metadata["answerFor"] == returned {
                let attachments = try CodexCompletionTranscriptEvidence.decodeAttachments(metadata["attachments"])
                try CodexCompletionTranscriptEvidence.validateBinding(metadata, sessionId: sessionId, runId: runId,
                    content: content, attachments: attachments, deliveryId: deliveryId, requestDigest: requestDigest)
                let response = ChatResponse(runId: runId, model: "explicit-assistant-reply", output: content, sessionId: sessionId,
                    attachments: attachments, terminalState: .completed)
                return (response, response, nil, false, .replyCompleted)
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
            let reason: TurnEngineResult.TerminalReason?
            if let raw = metadata["terminalReason"] {
                guard let value = raw.stringValue.flatMap(TurnEngineResult.TerminalReason.init(rawValue:)), value.state == state else {
                    throw MacChatTurnTranscriptProofReaderError.invalidEvidence
                }
                reason = value
            } else { reason = nil }
            let outboundReply = try savedOutboundReply(in: metadata)
            var response = ChatResponse(runId: runId, model: outcome.providerModel ?? "", reasoningEffort: outcome.reasoningEffort,
                output: content, sessionId: sessionId, attachments: attachments, terminalState: state)
            if case .int(let count)? = metadata["workingCommentaryChars"] { response.workingCommentaryCharacters = Int(count) }
            if state != .completed {
                response.runtimeStatus = reason == .approvalRequired ? "waiting for approval"
                    : reason == .interactionRequired ? "waiting on you" : state.rawValue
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
            let envelope = TurnEnvelope.fromPersistedMetadata(metadata["envelope"])
            let heardID = envelope?.answerExperienceID ?? outcome.turnID
            var recordedTurn = Turn(dataRoot: dataRoot, id: outcome.turnID, run: runId, session: sessionId)
            recordedTurn.envelope = envelope
                ?? fields["source"]?.stringValue.map { TurnEnvelope(surface: ChatThreadKind.surface(transcriptSource: $0)) }
            if let origin = metadata["origin"] {
                recordedTurn.origin = try origin.decoded(as: ChatMessageOrigin.self)
            }
            let line = ContactThread.Line(fields)
            let sources = line.steeredBy + (metadata["untrusted_sources"]?.arrayValue?.compactMap(\.stringValue) ?? ["unrecorded"])
                + (line.contact ? [line.stamp.source ?? "another agent"] : [])
            await Self.recordAnswer(runID: runId, heardID: heardID, evidence: answerRef, state: state,
                dataRoot: dataRoot, words: content, attachments: response.attachments ?? [],
                steeredBy: line.provenanceFailure == nil ? recordedTurn.steeringStamp(sources: sources) : ["unrecorded"],
                conversation: (sessionId, outcome.turnID))
            let repliedAt = fields["createdAt"]?.stringValue.flatMap { NativeTimestampFormat.parseISO8601FractionalFirst($0) }
            return (delivery, response, repliedAt, metadata["careMomentOwed"] == .bool(true), reason)
        }
        if try silentTurn(dataRoot: dataRoot, sessionId: sessionId, runId: runId, turnId: turnId) != nil {
            let response = ChatResponse(runId: runId, model: "", output: "", sessionId: sessionId, terminalState: .completed)
            return (response, response, nil, false, .replyCompleted)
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
            elevated: checkpoint.answeredPeers ?? [], grants: checkpoint.answeringCards ?? [:])
        if let origin = checkpoint.hiddenInput?.origin {
            turn.origin = try JSONDecoder().decode(ChatMessageOrigin.self, from: origin.serializedData(pretty: false))
        }
        let choices = ReplyChoices { _ in }
        for choice in checkpoint.replyChoices ?? [] {
            if await ChatGeneratedImageArtifacts.replyCopyStands(choice, dataRoot: dataRoot) { choices.restore(choice) }
        }
        let saved = try await persistPartialIfNeeded(sessionId: sessionId, runId: runId, text: checkpoint.keptProse,
            attachments: ChatGeneratedImageArtifacts.attachments(choices.selections(for: turn)), cancelled: true, source: ChatThreadKind.transcriptSource(surface: checkpoint.surface),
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
            if let checkpoint { _ = TurnCheckpointWriter.persist(checkpoint, dataRoot: dataRoot) }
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
        if sessionId == Attention.stream || checkpoint?.attentionDeliveries?.isEmpty == false {
            guard let state = record.terminalState else { throw CocoaError(.fileReadCorruptFile) }
            try await MindStream.finishThoughts(readBy: reader, checkpoint: checkpoint, ending: .init(state: state, reply: response),
                cognition: (cognitiveRuntime as? MindLifetime)?.runtime)
        }
        if replySaved, let checkpoint, !deliveryPending, checkpoint.canRetire(confirmingProse: record.confirmsCheckpointProse) {
            do { try checkpoint.remove(dataRoot: dataRoot) }
            catch { nativeLog("Turn checkpoint cleanup remains owed: %@", error.localizedDescription) }
        }
    }

    struct ResumedHistory: Sendable {
        let messages: [HistoryChatMessage]
        let rows: [HistoryChatMessage]
        let origin: Result<AfterTurnOrigin?, any Error>
        let input: Result<[String: JSONValue]?, any Error>
        let resumed: ResumedRows
    }

    @concurrent static func resumedHistory(_ checkpoint: TurnCheckpoint, reader: SessionHistoryReader) async throws -> ResumedHistory {
        let history = try await reader.messagesWithStats(forSessionId: checkpoint.sessionId)
        let rows = try history.messages.filter { try $0.replayShape.runID == checkpoint.runId && SessionHistoryPromptRenderer.renderable($0) != nil }
        let asked = rows.first { $0.role == "user" }
        return ResumedHistory(messages: history.messages, rows: rows,
            origin: Result {
                try incomingUser(in: history.messages, sessionId: checkpoint.sessionId, runId: checkpoint.runId).origin
            },
            input: Result { try asked?.opened()["metadata"]?.objectValue },
            resumed: ResumedRows(asked: asked != nil, dispatches: rows.filter(\.replayShape.isTool).map { row in
                Result { try TurnEngine.savedDispatch(row) }
            }))
    }

    static func historyBoundary(_ checkpoint: TurnCheckpoint, in messages: [HistoryChatMessage]) throws -> String? {
        if let id = checkpoint.replacementUserMessageID {
            try SessionHistoryTail.requireQuestion(id, in: messages)
            return id
        }
        let joinedRuns = Set((checkpoint.log ?? []).compactMap { $0.objectValue?["arrival"]?.objectValue?["run"]?.stringValue })
        guard let boundary = messages.first(where: { row in
            guard row.role == "user", let run = row.savedRunID else { return false }
            return run == checkpoint.runId || joinedRuns.contains(run)
        }) else { return nil }
        guard let id = boundary.savedMessageID else {
            throw ChatOrchestrationError.underlying("The resumed turn's history boundary has no row identity; repair its transcript.")
        }
        return id
    }

    private func settleRecoveredReply(_ saved: ReplyEvidence, checkpoint: TurnCheckpoint, history: ResumedHistory,
                                      careWakes: [CognitiveCareWake]?, restoredTurn: Turn, taint: PeerDataTaint,
                                      work: ChatTurnWork, turn: Turn) async throws -> ChatResponse {
        let response = saved.delivery
        let transcriptText = saved.transcript.output
        guard let state = response.terminalState else { throw MacChatTurnTranscriptProofReaderError.invalidEvidence }
        let counters = TurnEngineResult.LoopCounters(restoring: checkpoint.log ?? [])
        var payload: [String: JSONValue] = [
            "schema": .string("metacognition.observed.v1"), "status": .string(state.rawValue),
            "observedBy": .string("checkpoint_recovery"), "emptyReplyRoundCount": .int(Int64(counters.emptyReplyRoundCount)),
            "silence": response.isSilentCompletion ? .string(checkpoint.turnId) : .null,
        ]
        payload["terminalReason"] = saved.reason.map { .string($0.rawValue) }
        let terminal = TurnTraceEvent(turnId: checkpoint.turnId, kind: saved.reason?.traceKind ?? "turn.terminal",
            sessionId: checkpoint.sessionId, surface: checkpoint.surface, payload: .object(payload), turn: turn)
        try await settle { [self, restoredTurn] in
            if saved.careMomentOwed, checkpoint.sessionId == Happening.stream, let careWakes, !careWakes.isEmpty,
               !transcriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let origin = try history.origin.get() else {
                    throw ChatOrchestrationError.underlying("The saved care reply's opening row is missing; repair its transcript.")
                }
                let careTurn = restoredTurn.with(\.peerSteering, taint).with(\.afterTurnOrigin, origin).with(\.careWakes, careWakes)
                try await engine.recordRecoveredCareReply(userMessage: checkpoint.userMessage, assistantMessage: transcriptText,
                    sessionId: checkpoint.sessionId, surface: checkpoint.surface, repliedAt: saved.repliedAt, turn: careTurn, work: work)
            }
            var reader = restoredTurn.with(\.peerSteering, taint)
            if checkpoint.sessionId == Attention.stream {
                let reads = history.resumed.dispatches.compactMap { try? $0.get().record }
                let origin = try? history.origin.get()
                let observation = ToolLoopTraceObservation()
                observation.record(counters, dispatches: reads, reply: transcriptText)
                reader = reader.with(\.observation, observation).with(\.careWakes, careWakes ?? []).with(\.afterTurnOrigin, origin)
            }
            try await settleTurnCheckpoint(terminal, sessionId: checkpoint.sessionId, runId: checkpoint.runId,
                replySettlement: .success(transcriptText), turn: reader, response: saved.delivery)
        }
        return response
    }

    func resumeTurn(_ checkpoint: TurnCheckpoint, request: TurnRequest,
                    progress: TurnEventSink? = nil, turn: Turn, work: ChatTurnWork) async throws -> ChatResponse? {
        guard try DataRootLife.isCurrent(checkpoint.lifeID, in: dataRoot) else { throw CancellationError() }
        let history = try await Self.resumedHistory(checkpoint, reader: history), rows = history.rows
        let careWakes = try checkpoint.careWakes.map {
            try JSONDecoder().decode([CognitiveCareWake].self, from: $0.serializedData(pretty: false))
        }
        var restoredTurn = turn
        restoredTurn.fileAccess = checkpoint.fileAccess
        if let ceiling = checkpoint.fileAccessCeiling { restoredTurn.fileAccessCeiling = ceiling }
        let sources = rows.flatMap { row -> [String] in
            guard case .array(let saved)? = row.facts["untrusted_sources"] else { return [] }
            return saved.compactMap { if case .string(let source) = $0, !PeerDataTaint.routeLabels.contains(source) { return source }; return nil }
        }
        let admitted = PeerDataTaint.carried(turn: turn, surface: request.surface)
        let restoring = (checkpoint.peerSources ?? []) + (checkpoint.answeredPeers ?? []) + sources + admitted.sources
        let elevated = (checkpoint.answeredPeers ?? []) + admitted.elevated
        let grants = (turn.peerSteering?.grants ?? [:]).merging(checkpoint.answeringCards ?? [:]) { $1 }
        let taint = PeerDataTaint(dataRoot: turn.dataRoot, restoring: restoring, elevated: elevated, grants: grants)
        if let saved = try await Self.savedReplyEvidence(dataRoot: dataRoot, sessionId: checkpoint.sessionId,
                                                         runId: checkpoint.runId, turnId: checkpoint.turnId) {
            return try await settleRecoveredReply(saved, checkpoint: checkpoint, history: history, careWakes: careWakes,
                                                  restoredTurn: restoredTurn, taint: taint, work: work, turn: turn)
        }
        let unbound = try MessageDelivery.unboundInput(checkpoint, among: history.messages)
        let evidence = try await TurnTracePersistLane(dataRootOverride: dataRoot)
            .terminalEvidence(forTurn: checkpoint.turnId, acceptedAt: unbound?.waiting == true ? nil : checkpoint.acceptedAt)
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
            try await settle { try await MindStream.finishConfirmedArrivals(delivered, in: checkpoint, reader: reader) }
        }
        restoredTurn = try await MindStream.restoreThought(checkpoint, turn: restoredTurn)
        let resumed = PeerDataTaint(dataRoot: turn.dataRoot,
            restoring: restoring + (restoredTurn[MindStream.ThoughtRun.self]?.steering ?? []), elevated: elevated, grants: grants)
        var request = request
        if let id = checkpoint.replacementAssistantMessageID { restoredTurn.rows.replacementAssistantMessageID = id }
        request.careWakes = careWakes
        if let boundary = try Self.historyBoundary(checkpoint, in: history.messages) { restoredTurn.rows.replacementUserMessageID = boundary }
        if let input = checkpoint.hiddenInput {
            request.message = checkpoint.userMessage
            request.suppressUserAppend = checkpoint.attentionBatchID == nil || rows.contains { $0.role == "user" }
            request.persona = input.persona
            request.attribution = input.attribution
            if let question = checkpoint.replacementUserMessageID,
               let row = history.messages.first(where: { $0.savedMessageID == question && $0.role == "user" }) {
                request.draftRevision = try DraftRevision.recorded(in: row.opened()["metadata"]?.objectValue)
            }
            request.origin = .some(try input.origin.map {
                try JSONDecoder().decode(ChatMessageOrigin.self, from: $0.serializedData(pretty: false))
            })
            request.attachments = try CodexCompletionTranscriptEvidence.restored(input.attachments, dataRoot: dataRoot)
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
            guard history.resumed.asked else {
                throw ChatOrchestrationError.underlying("The resumed turn's saved user message is missing; repair its transcript.")
            }
            guard let metadata = try history.input.get() else {
                throw ChatOrchestrationError.underlying("The resumed turn's input metadata is missing; repair its transcript.")
            }
            request.attribution = .recorded(in: metadata)
            request.draftRevision = try DraftRevision.recorded(in: metadata)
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
            request.attachments = try CodexCompletionTranscriptEvidence.savedAttachments(metadata["attachments"], dataRoot: dataRoot)
        }
        if case .some(.some(var origin)) = request.origin, let elevated = origin.elevatedPeerSources {
            origin.peerSources = Array(Set((origin.peerSources ?? []) + elevated)).sorted()
            origin.elevatedPeerSources = nil
            request.origin = .some(origin)
        }
        restoredTurn.modelSurface = checkpoint.modelSurface
        for id in checkpoint.outstandingJobs ?? [] { restoredTurn.openedJob(id) }
        let turn = restoredTurn
        var record = checkpoint
        try await work.journal?.resume()
        if let unbound {
            try await MessageDelivery.take(turn.with(\.rows.pinnedUserMessageID, unbound.id), in: checkpoint.sessionId)
        }
        return try await holding(turn.with(\.peerSteering, resumed)) { turn in
        record.peerSources = resumed.checkpointSources
        record.answeredPeers = resumed.elevatedSources
        record.answeringCards = resumed.grants
        return try await TurnTraceContext.$turnId.withValue(record.turnId) {
        try await holding(turn.with(\.resumingCheckpoint, record)) { turn in
        try await holding(work.with(\.resumed, history.resumed)) { work in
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
