import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import NativeAgentShared
import ProviderRouting
import MacNerves
// Blueprint: | `TurnRunner+TranscriptAppend.swift` | Compose transcript rows, measure what a row shows, whoever sent it, stamp provenance and what an answer stood on, commit under lock and publish, a piece in Make the user held as they wrote keeping where they said it; a replay returns the reader of the original message |

extension TurnRunner {
    @discardableResult
    func appendMessage(
        sessionId: String,
        role: String,
        content: String,
        outboundReply: String? = nil,
        runId: String?,
        attachments: [MultimodalAttachment],
        persona: String? = nil,
        source: String,
        recalledMemoryIds: [String] = [],
        canonicalAssistantCompletion: Bool = false,
        outcomeResult: TurnEngineResult? = nil,
        terminalReason: TurnEngineResult.TerminalReason? = nil,
        outcomeContext: TurnContext? = nil,
        outcomeTurnID: String? = nil,
        responseOutcomeStatus: String? = nil,
        responseFailure: String? = nil,
        providerRefusal: Bool = false,
        providerRefusalDraft: Bool = false,
        failureWork: String? = nil,
        expectedLastMessageID: String? = nil,
        mechanicalRow: CognitiveMechanicalRowKind? = nil,
        requestedResultIntent: JSONValue? = nil,
        agentConversationSendID: String? = nil,
        agentConversationSendByPerson: Bool = false,
        answerFor: String? = nil,
        returnedAnswer: HistoryChatMessage? = nil,
        beforeAppend: (@Sendable () async throws -> Void)? = nil,
        proactiveSpeechIdempotencyKey: String? = nil,
        awaitingConsumption: Bool = false,
        messageId: String = UUID().uuidString,
        onNotice: (@Sendable (String, String) async -> Void)? = nil,
        turn: Turn
    ) async throws -> AfterTurnOrigin? {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw ChatOrchestrationError.underlying("invalid chat session id")
        }
        let partial = responseOutcomeStatus == "partial" || responseOutcomeStatus == "cancelled"
        let messageSource = ChatThreadKind.normalizedSource(source)
        let messageSurface = ChatThreadKind.surface(transcriptSource: messageSource)
        let sessionsPath = DataRootPaths.chatSessionIndex(in: dataRoot)
        let sessions = try SessionConversation(rows: partial ? [] : ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath))
        let sessionKind: ChatThreadKind
        if turn.rows.ownedSessionID == sessionId, let declared = turn.rows.threadKind {
            sessionKind = declared
        } else {
            sessionKind = sessions.kind(sessionId) ?? turn.rows.threadKind
                ?? ChatThreadKind.inferred(fromSource: messageSource)
        }
        let path = DataRootPaths.liveTranscript(safeSessionId, in: dataRoot)
        let persistedAt = clock()
        let createdAt = role == "user"
            ? turn.rows.importedMessageCreatedAt ?? NativeTimestampFormat.fractionalZulu(persistedAt)
            : NativeTimestampFormat.fractionalZulu(persistedAt)
        var call = TranscriptAppend(sessionId: sessionId, role: role, content: content, runId: runId,
            attachments: attachments, persona: persona, source: source, recalledMemoryIds: recalledMemoryIds,
            canonicalAssistantCompletion: canonicalAssistantCompletion, outcomeResult: outcomeResult,
            outcomeContext: outcomeContext, outcomeTurnID: outcomeTurnID,
            responseOutcomeStatus: responseOutcomeStatus, responseFailure: responseFailure,
            providerRefusal: providerRefusal, providerRefusalDraft: providerRefusalDraft, failureWork: failureWork,
            mechanicalRow: mechanicalRow, requestedResultIntent: requestedResultIntent,
            agentConversationSendID: agentConversationSendID,
            agentConversationSendByPerson: agentConversationSendByPerson, answerFor: role == "assistant" ? answerFor : nil,
            proactiveSpeechIdempotencyKey: proactiveSpeechIdempotencyKey, awaitingConsumption: awaitingConsumption,
            messageId: messageId, onNotice: onNotice, turn: turn, safeSessionId: safeSessionId, partial: partial,
            messageSource: messageSource, messageSurface: messageSurface, sessionsPath: sessionsPath,
            sessionKind: sessionKind, path: path, persistedAt: persistedAt, createdAt: createdAt)
        try await composeTranscriptRow(&call, terminalReason: terminalReason)
        if let returnedAnswer, answerFor != nil, let sources = returnedAnswer.facts["untrusted_sources"]?.arrayValue {
            let current = call.metadata["untrusted_sources"]?.arrayValue ?? []
            call.metadata["untrusted_sources"] = .array(current + sources.filter { !current.contains($0) })
            call.metadata[AnswerGround.key] = returnedAnswer.facts[AnswerGround.key]
        }
        await stampTranscriptProvenance(&call, outboundReply: outboundReply)
        let messageRow: JSONValue = .object(call.record)
        ChatSessionIndexFile.beginTranscriptIndexSync(at: path)
        defer { ChatSessionIndexFile.endTranscriptIndexSync(at: path) }
        let (appended, replacedTurnTraceID, existingUserOrigin): (Bool, String?, AfterTurnOrigin?) = try await DurableFiles.withFileLock(path) {
            try await beforeAppend?()
            return try await Self.lockedTranscriptWrite(messageRow, path: path, sessionId: sessionId, role: role, content: content,
                runId: runId, agentConversationSendID: agentConversationSendID,
                agentConversationSendByPerson: agentConversationSendByPerson, awaitingConsumption: awaitingConsumption,
                answerFor: answerFor, expectedLastMessageID: expectedLastMessageID,
                canonicalAssistantCompletion: canonicalAssistantCompletion, turn: turn)
        }
        guard appended else { return existingUserOrigin }
        let origin = await publishTranscriptRow(call, replacedTurnTraceID: replacedTurnTraceID)
        if requestedResultIntent != nil { ReplyRecovery.ResultsChanged(root: dataRoot).post() }
        return origin
    }

    private func composeTranscriptRow(_ call: inout TranscriptAppend, terminalReason: TurnEngineResult.TerminalReason?) async throws {
        let (sessionId, role, content, runId) = (call.sessionId, call.role, call.content, call.runId)
        let (attachments, messageId, turn, responseOutcomeStatus) = (call.attachments, call.messageId, call.turn, call.responseOutcomeStatus)
        let (responseFailure, canonicalAssistantCompletion, outcomeResult, outcomeContext) = (call.responseFailure, call.canonicalAssistantCompletion, call.outcomeResult, call.outcomeContext)
        let (outcomeTurnID, awaitingConsumption, proactiveSpeechIdempotencyKey, agentConversationSendID) = (call.outcomeTurnID, call.awaitingConsumption, call.proactiveSpeechIdempotencyKey, call.agentConversationSendID)
        let (agentConversationSendByPerson, answerFor, failureWork, requestedResultIntent) = (call.agentConversationSendByPerson, call.answerFor, call.failureWork, call.requestedResultIntent)
        let (partial, messageSource, messageSurface, sessionKind) = (call.partial, call.messageSource, call.messageSurface, call.sessionKind)
        let (persistedAt, createdAt) = (call.persistedAt, call.createdAt)
        let responseStatus = responseOutcomeStatus
            ?? (canonicalAssistantCompletion && role == "assistant" ? "persisted" : nil)
        let outcomeObservation = responseStatus.flatMap {
            ResponseOutcomeObservationV2.make(
                turnID: outcomeTurnID ?? turn.id,
                messageID: messageId,
                sessionID: sessionId,
                surface: messageSurface,
                observedAt: persistedAt,
                responsePersistence: $0,
                result: outcomeResult,
                context: outcomeContext
            )
        }
        var record: [String: JSONValue] = [
            "id": .string(messageId),
            "sessionId": .string(sessionId),
            "role": .string(role),
            "content": .string(content),
            "createdAt": .string(createdAt),
            "source": .string(messageSource),
        ]
        if !partial { record["threadKind"] = .string(sessionKind.rawValue) }
        if let runId { record["runId"] = .string(runId) }
        var metadata: [String: JSONValue] = ["untrusted_sources": .array(turn.steeringStamp().map(JSONValue.string))]
        if role == "user" {
            let attribution = turn.messageAttribution ?? MessageAttribution(.unknown, relay: .init(surface: messageSurface), evidence: .unknown)
            metadata["attribution"] = try JSONValue.fromEncodable(attribution)
        } else if role == "assistant", canonicalAssistantCompletion || agentConversationSendID != nil || agentConversationSendByPerson {
            let author: MessageAttribution.Speaker = agentConversationSendByPerson ? .owner
                : turn.workingHelper.map { .helper(id: $0.id.uuidString) } ?? .myself
            metadata["attribution"] = try JSONValue.fromEncodable(MessageAttribution(author, relay: .init(surface: messageSurface)))
        }
        if role == "assistant", canonicalAssistantCompletion, responseStatus == "persisted",
           terminalReason == .replyCompleted, outcomeResult?.completionState == .completed,
           outcomeTurnID == turn.id, !ChatTurnSteering.hasPersonWaiting(sessionId) {
            if let edge = outcomeResult?.answerEdge, edge.matches(content) {
                metadata["answerEdge"] = try JSONValue.fromEncodable(edge)
            }
            if let choice = outcomeResult?.readOn, choice.matches(content), choice.question == turn.rows.pinnedUserMessageID {
                metadata["readOn"] = try JSONValue.fromEncodable(choice)
            }
        }
        if role == "user", let inHand = turn.rows.inHand { metadata["inHand"] = try JSONValue.fromEncodable(inHand) }
        if role == "user", turn.messageAttribution?.speaker == .owner, let view = turn.rows.viewpoint?.checked(in: sessionId) {
            metadata[MessageViewpoint.key] = try JSONValue.fromEncodable(view)
        }
        if role == "user", let heardTo = turn.rows.heardTo { metadata[HeardTo.key] = try JSONValue.fromEncodable(heardTo) }
        if role == "user", let draft = turn.rows.draftRevision { metadata[DraftRevision.key] = try JSONValue.fromEncodable(draft) }
        if role == "user", let frame = turn[FramedReply.Held.self], content.utf8.starts(with: frame.content.utf8) {
            metadata[FramedReply.key] = frame.bounds
        }
        if role == "user", let query = turn.queryUserMessage {
            metadata["queryUserMessage"] = .string(query)
        }
        if partial {
            let cancelled = responseOutcomeStatus == "cancelled"
            record["cancelled"] = .bool(cancelled)
            metadata["partial"] = .bool(true)
            metadata["cancelled"] = .bool(cancelled)
            if let responseFailure { metadata["error"] = .string(responseFailure) }
            metadata["completionState"] = .string("incomplete")
        }
        if let reason = terminalReason ?? outcomeResult?.resolvedTerminalReason(dataRoot: dataRoot) {
            metadata["terminalState"] = .string(reason.state.rawValue)
            metadata["terminalReason"] = .string(reason.rawValue)
            if outcomeResult == nil { metadata["completionState"] = .string("incomplete") }
        }
        if role == "user", turn[MessageDelivery.Taken.self] {
            metadata[MessageDelivery.key] = MessageDelivery.receipt(turn: turn.id, run: turn.run)
        }
        if awaitingConsumption { metadata["awaitingConsumption"] = .bool(true) }
        if let proactiveSpeechIdempotencyKey {
            metadata["proactiveSpeechIdempotencyKey"] = .string(proactiveSpeechIdempotencyKey)
        }
        if let agentConversationSendID { metadata["dotClientUserMessageID"] = .string(agentConversationSendID) }
        if agentConversationSendByPerson {
            metadata["byPerson"] = .bool(true)
            if let id = turn.userInitiatedSend?.messageID { metadata["personMessageID"] = .string(id) }
        }
        if let answerFor { metadata["answerFor"] = .string(answerFor) }
        if let failureWork, role == "assistant" { metadata["failureWork"] = .string(failureWork) }
        if let requestedResultIntent { metadata["resultDelivery"] = requestedResultIntent }
        if !attachments.isEmpty {
            var arr: [JSONValue] = []
            for (index, a) in attachments.enumerated() {
                var held = PersistedAttachment(a)
                held.name = a.name ?? ""
                if partial { held.utterance = nil }
                held.path = a.path.flatMap { $0.isEmpty ? nil : $0 }
                if held.path == nil, role == "user", !a.base64.isEmpty {
                    guard let runId, NativeAgentChatSessionID.normalizedPathComponent(runId) == runId,
                          let bytes = Data(base64Encoded: a.base64) else {
                        throw ChatOrchestrationError.underlying("Couldn't save this turn's attachment for restart recovery.")
                    }
                    held.path = try await Self.persistAttachment(bytes, of: a,
                        chatRoot: dataRoot.appendingPathComponent("chat"), runId: runId, index: index).path
                }
                if held.shape == nil, let path = held.path { held.shape = await Sight.shape(of: URL(fileURLWithPath: path)) }
                arr.append(try JSONValue.fromEncodable(held))
            }
            metadata["attachments"] = .array(arr)
        }
        call.record = record
        call.metadata = metadata
        call.outcomeObservation = outcomeObservation
    }

    private func stampTranscriptProvenance(_ call: inout TranscriptAppend, outboundReply: String?) async {
        var record = call.record
        var metadata = call.metadata
        let outcomeObservation = call.outcomeObservation
        let (sessionId, role, content, runId) = (call.sessionId, call.role, call.content, call.runId)
        let (attachments, persona, mechanicalRow, turn) = (call.attachments, call.persona, call.mechanicalRow, call.turn)
        let (providerRefusal, providerRefusalDraft, canonicalAssistantCompletion, outcomeContext) = (call.providerRefusal, call.providerRefusalDraft, call.canonicalAssistantCompletion, call.outcomeContext)
        let (outcomeResult, outcomeTurnID, safeSessionId, messageSurface) = (call.outcomeResult, call.outcomeTurnID, call.safeSessionId, call.messageSurface)
        let persistedAt = call.persistedAt
        if let persona, !persona.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metadata["persona"] = .string(persona)
        }
        if let mechanicalRow {
            metadata[CognitiveMechanicalRowKind.metadataKey] = .string(mechanicalRow.rawValue)
        }
        if providerRefusal { metadata["provider_refusal"] = .bool(true) }
        if providerRefusalDraft { metadata["provider_refusal_draft"] = .bool(true) }
        let originProvenance = call.originProvenance
        if let origin = originProvenance {
            var originObject: [String: JSONValue] = [
                "surface": .string(origin.surface),
            ]
            if let agent = origin.agent,
               !agent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                originObject["agent"] = .string(agent)
            }
            if let replyTo = origin.replyTo { originObject["replyTo"] = .string(replyTo) }
            if let authored = origin.authored { originObject["authored"] = .string(authored.rawValue) }
            let steer = PeerDataTaint.carried(turn: turn, surface: messageSurface)
            originObject["peerSources"] = .array(steer.sources.map(JSONValue.string))
            originObject["elevatedPeerSources"] = .array(steer.elevated.map(JSONValue.string))
            metadata["origin"] = .object(originObject)
        }
        let turnEnvelope: TurnEnvelope = {
            let live = TurnEnvelope.current(turn: turn, surface: messageSurface)
            guard let origin = originProvenance else { return live }
            return live.replacing(surface: origin.surface, agent: .some(origin.agent))
        }()
        metadata["envelope"] = turnEnvelope.persistedMetadata()
        let outboundReply: String? = if let outboundReply, !outboundReply.utf8.elementsEqual(content.utf8) {
            outboundReply
        } else { nil }
        if let outboundReply { metadata[Self.outboundReplyKey] = .string(outboundReply) }
        if role == "assistant", let commentary = outcomeResult?.workingCommentaryCharacters, commentary > 0 {
            if commentary < content.count {
                metadata["workingCommentaryChars"] = .int(Int64(commentary))
            } else if let outboundReply, commentary <= outboundReply.count {
                metadata[Self.outboundWorkingCommentaryKey] = .int(Int64(commentary))
            }
        }
        if canonicalAssistantCompletion,
           role == "assistant",
           let binding = turn.rows.codexCompletion,
           !binding.deliveryId.isEmpty,
           !binding.requestDigest.isEmpty {
            let executedModel = outcomeContext?.modelId
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let completionModel = if let executedModel, !executedModel.isEmpty {
                executedModel
            } else { binding.model }
            let completionEffort = outcomeContext?.reasoningEffort
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var completion: [String: JSONValue] = [
                "deliveryId": .string(binding.deliveryId),
                "requestDigest": .string(binding.requestDigest),
                "model": .string(completionModel),
                "responseDigest": .string(CodexCompletionTranscriptEvidence.responseDigest(
                    sessionId: sessionId,
                    runId: runId ?? "",
                    content: content,
                    attachments: attachments,
                    outboundReply: outboundReply,
                    outboundWorkingCommentary: metadata[Self.outboundWorkingCommentaryKey]
                )),
            ]
            if let effort = completionEffort?.isEmpty == false
                ? completionEffort
                : binding.reasoningEffort {
                completion["reasoningEffort"] = .string(effort)
            }
            metadata["codexCompletion"] = .object(completion)
        }
        if let outcomeObservation, role == "assistant" {
            metadata["turnTraceId"] = .string(outcomeObservation.turnID)
            metadata["outcomeObservation"] = outcomeObservation.jsonValue
        }
        if role == "assistant", let result = outcomeResult {
            metadata["completionState"] = .string(result.completionState == .incomplete ? "incomplete" : "completed")
            if turn.canReadAccountBalance { metadata[AnswerGround.readingKey] = outcomeContext?.accountReading?.delivered }
            metadata[AnswerGround.key] = await AnswerGround.made(by: outcomeTurnID ?? turn.id, on: turnTraceBus, dataRoot: dataRoot)
            if !turn.careWakes.isEmpty, result.afterReply?.recordsMemory == true { metadata["careMomentOwed"] = .bool(true) }
            if !result.toolDispatches.isEmpty {
                let writtenFiles = ChatWrittenFileArtifacts.files(from: result.toolDispatches)
                if !writtenFiles.isEmpty {
                    metadata["outputFiles"] = .array(writtenFiles.map(\.reference))
                }
                let outcomeID = outcomeTurnID ?? turn.id
                let accepted = (try? TurnCheckpoint.read(dataRoot: dataRoot, sessionId: safeSessionId, turnId: outcomeID))?.acceptedAt
                if let world = await ChatWrittenFileArtifacts.world(from: result.toolDispatches,
                        since: accepted ?? persistedAt.addingTimeInterval(-Double(result.elapsedMs) / 1000), dataRoot: dataRoot, turn: turn) {
                    metadata["world"] = world
                }
            }
        } else if canonicalAssistantCompletion, role == "assistant" {
            metadata["completionState"] = .string("completed")
        }
        record["metadata"] = .object(metadata)
        call.record = record
        call.metadata = metadata
    }

    struct ArrivalStands: Error { let turnID: String? }

    private static func lockedTranscriptWrite(
        _ messageRow: JSONValue, path: URL, sessionId: String, role: String, content: String, runId: String?,
        agentConversationSendID: String?, agentConversationSendByPerson: Bool, awaitingConsumption: Bool,
        answerFor: String?, expectedLastMessageID: String?, canonicalAssistantCompletion: Bool, turn: Turn
    ) async throws -> (Bool, String?, AfterTurnOrigin?) {
        var messageRow = messageRow
        if let answerFor, role == "assistant" {
            let saved = try await StandingTranscripts.saved(at: path)
            if saved.rows.contains(where: { $0.role == "assistant" && $0.facts["answerFor"] == .string(answerFor) }) {
                return (false, nil, nil)
            }
            if let missing = saved.transcript?.replay.missing { throw missing }
        }
        if let sendID = agentConversationSendID {
            let saved = try await StandingTranscripts.saved(at: path)
            let matches = saved.rows.filter { $0.facts["dotClientUserMessageID"] == .string(sendID) }
            if !matches.isEmpty {
                guard matches.count == 1, matches[0].role == "assistant", matches[0].says(content),
                      (matches[0].facts["byPerson"] == .bool(true)) == agentConversationSendByPerson else {
                    throw ChatOrchestrationError.underlying("This send identity already has different or repeated words; repair its transcript.")
                }
                return (false, nil, nil)
            }
        }
        if role == "user", let runId {
            let saved = try await StandingTranscripts.saved(at: path)
            messageRow = CrossedMessage.withOutcome(messageRow, in: sessionId, among: saved)
            let fields = messageRow.objectValue, id = fields?["id"]?.stringValue
            var submitted: HistoryChatMessage?, identified: HistoryChatMessage?
            var repeatedRun = false, repeatedID = false
            for row in saved.rows {
                if row.role == "user", row.row.savedSession == sessionId, row.savedRunID == runId {
                    if submitted == nil { submitted = row } else { repeatedRun = true }
                }
                if let id, row.row.identity == id {
                    if identified == nil { identified = row } else { repeatedID = true }
                }
            }
            if let row = submitted {
                guard !repeatedRun, row.says(content) else {
                    throw ChatOrchestrationError
                        .underlying("This input run already has a different or repeated saved user row; repair its transcript before resuming")
                }
                guard let origin = try Self.incomingUser(in: saved.rows, sessionId: sessionId, runId: runId).origin else {
                    throw ChatOrchestrationError.underlying("The saved input has no readable row identity; repair its transcript before resuming")
                }
                if !awaitingConsumption, row.facts["awaitingConsumption"] != nil {
                    try await Self.clearQueueMarker(of: row, in: saved, reader: turn[MessageDelivery.Taken.self] ? turn.id : nil)
                }
                return (false, nil, origin)
            }
            if let fields, let row = identified {
                guard !repeatedID, row.role == "user", row.row.savedSession == sessionId, row.says(content) else {
                    throw ChatOrchestrationError.underlying("This message's identity already has different words; repair its transcript before sending.")
                }
                if let standing = try MessageDelivery.standing(row, among: saved.rows, root: turn.dataRoot) { throw standing }
                try await saved.add(fields, insteadOf: row)
                return (true, nil, nil)
            }
        }
        if let expectedLastMessageID {
            guard try Self.lastMessageID(at: path) == expectedLastMessageID else {
                throw ChatOrchestrationError.underlying("The conversation changed before the reply could be saved. Reopen it before replying.")
            }
        }
        if canonicalAssistantCompletion,
           role == "assistant",
           let replacementID = turn.rows.replacementAssistantMessageID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !replacementID.isEmpty {
            let saved = try await StandingTranscripts.saved(at: path), rows = saved.rows
            let matching = rows.indices.filter { rows[$0].row.identity == replacementID }
            guard matching.count == 1, let index = matching.first else {
                throw ChatOrchestrationError.underlying(
                    "regenerate replacement target must identify exactly one persisted message"
                )
            }
            guard rows[index].role == "assistant" else {
                throw ChatOrchestrationError.underlying(
                    "regenerate replacement target is not an assistant message"
                )
            }
            let ownRetryReceipt: (HistoryChatMessage) throws -> Bool = { row in
                guard let runId, !runId.isEmpty, row.role == "tool", row.savedRunID == runId, row.row.savedSession == sessionId,
                      row.savedMessageID != nil, case .string(let kind)? = row.facts["kind"],
                      case .string(let toolName)? = try row.opened()["metadata"]?.objectValue?["toolName"], !toolName.isEmpty
                else { return false }
                return kind == ChatTranscriptToolMessageKind.toolUse
                    || kind == ChatTranscriptToolMessageKind.approvalPending
                    || kind == ChatTranscriptToolMessageKind.approvalTakenBack
                    || kind == InlineInteractionWire.transcriptKind
            }
            func heardByRetry(_ row: HistoryChatMessage) -> Bool {
                row.role == "user" && row.row.savedSession == sessionId && row.facts["awaitingConsumption"] != .bool(true)
                    && runId != nil && ExchangeLineage.Receipt(row.facts)?.run == runId
            }
            let place = try rows[(index + 1)...].firstIndex { try !heardByRetry($0) && !ownRetryReceipt($0) } ?? rows.endIndex
            guard place == rows.endIndex, let replay = saved.transcript?.replay,
                  let answer = replay.messages.lastIndex(where: { $0.savedMessageID == replacementID }),
                  let retry = replay.retry(in: sessionId, through: answer + 1), retry.answer == answer,
                  let first = retry.questions.first, let questionID = replay.messages[first].savedMessageID,
                  turn.rows.replacementUserMessageID == questionID else {
                throw ChatOrchestrationError.underlying("The conversation changed. I kept the original answer.")
            }
            let answered = rows[index]
            try await saved.add(try Self.answeringAgain(messageRow, after: answered), insteadOf: answered, after: rows[place - 1])
            return (true, OutcomeTraceIdentity.normalized(answered.facts["turnTraceId"]?.stringValue), nil)
        } else {
            var row = messageRow
            if role == "assistant", let replaced = turn.rows.replacementAssistantMessageID?.trimmedNonEmpty,
               let answered = try await StandingTranscripts.saved(at: path).rows.last(where: { $0.row.identity == replaced }) {
                row = .object(try Self.answeringAgain(row, after: answered))
            }
            try await ContactThread.append(row, to: path)
            return (true, nil, nil)
        }
    }

    private static func answeringAgain(_ row: JSONValue, after answered: HistoryChatMessage) throws -> [String: JSONValue] {
        guard var fields = row.objectValue else { throw CocoaError(.coderInvalidValue) }
        guard let question = answered.facts["questionRunId"]?.stringValue ?? answered.savedRunID else { return fields }
        var metadata = fields["metadata"]?.objectValue ?? [:]
        metadata["questionRunId"] = .string(question)
        let earlier = (answered.facts["earlierRunIds"]?.arrayValue?.compactMap(\.stringValue) ?? []) + [answered.savedRunID].compactMap { $0 }
        metadata["earlierRunIds"] = .array(earlier.filter { $0 != question }.map(JSONValue.string))
        fields["metadata"] = .object(metadata)
        return fields
    }

    private func publishTranscriptRow(_ call: TranscriptAppend, replacedTurnTraceID: String?) async -> AfterTurnOrigin? {
        let (sessionId, role, content, runId) = (call.sessionId, call.role, call.content, call.runId)
        let (source, messageId, turn, onNotice) = (call.source, call.messageId, call.turn, call.onNotice)
        let (recalledMemoryIds, mechanicalRow, partial) = (call.recalledMemoryIds, call.mechanicalRow, call.partial)
        let (messageSource, sessionsPath, path, persistedAt) = (call.messageSource, call.sessionsPath, call.path, call.persistedAt)
        let (createdAt, metadata, originProvenance) = (call.createdAt, call.metadata, call.originProvenance)
        ChatHistoryIndex.absorb(path, dataRoot: dataRoot)
        if role == "assistant" {
            for sent in call.attachments.compactMap(\.path) { MakeStudio(dataRoot: dataRoot).went(URL(fileURLWithPath: sent)) }
        }
        if role == "user", let held = turn.rows.inHand {
            await MakeStudio(dataRoot: dataRoot).said(held, message: messageId, in: sessionId, at: createdAt)
        }
        if let targetTurnID = OutcomeTraceIdentity.normalized(replacedTurnTraceID),
           let reactionTurnID = OutcomeTraceIdentity.normalized(turn.id),
           targetTurnID != reactionTurnID {
            TurnTraceBus.fire(TurnTraceEvent(
                turnId: reactionTurnID,
                kind: "turn.reaction",
                sessionId: sessionId,
                surface: source,
                payload: .object([
                    "schema": .string("metacognition.reaction.v1"),
                    "controlAuthority": .bool(false),
                    "reaction": .string("explicit_retry"),
                    "targetTurnId": .string(targetTurnID),
                    "observedBy": .string("transcript.regenerate_replacement"),
                ]),
                turn: turn
            ), on: turnTraceBus)
        }
        do {
            try await syncSessionIndex(
                sessionId: sessionId,
                role: role,
                content: content,
                timestamp: createdAt,
                messagesPath: path,
                source: messageSource,
                metadata: partial ? nil : metadata,
                turn: turn)
        } catch {
            await Self.reportTranscriptWriteFailure(label: "appendMessage session index", path: sessionsPath,
                error: error, userText: partial
                    ? "Saved this turn's partial reply, but couldn't update the conversation list."
                    : "Saved the message, but couldn't update the conversation list.",
                onNotice: onNotice, turn: turn)
        }
        NotificationCenter.default.post(ChatTranscriptDidChange(sessionID: sessionId), subject: sessionId as NSString)
        if !partial { await observeCognitiveMessage(
            sessionId: sessionId,
            role: role,
            content: content,
            runId: runId,
            source: messageSource,
            createdAt: createdAt,
            messageId: messageId,
            origin: originProvenance,
            messageMetadata: metadata,
            recalledMemoryIds: recalledMemoryIds,
            mechanicalRow: mechanicalRow
        ) }
        return role == "user" ? AfterTurnOrigin(sessionId: sessionId, runId: runId,
            messageId: messageId, occurredAt: persistedAt, userMessage: content, attribution: .recorded(in: metadata)) : nil
    }

    private struct TranscriptAppend {
        let sessionId: String
        let role: String
        let content: String
        let runId: String?
        let attachments: [MultimodalAttachment]
        let persona: String?
        let source: String
        let recalledMemoryIds: [String]
        let canonicalAssistantCompletion: Bool
        let outcomeResult: TurnEngineResult?
        let outcomeContext: TurnContext?
        let outcomeTurnID: String?
        let responseOutcomeStatus: String?
        let responseFailure: String?
        let providerRefusal: Bool
        let providerRefusalDraft: Bool
        let failureWork: String?
        let mechanicalRow: CognitiveMechanicalRowKind?
        let requestedResultIntent: JSONValue?
        let agentConversationSendID: String?
        let agentConversationSendByPerson: Bool
        let answerFor: String?
        let proactiveSpeechIdempotencyKey: String?
        let awaitingConsumption: Bool
        let messageId: String
        let onNotice: (@Sendable (String, String) async -> Void)?
        let turn: Turn
        let safeSessionId: String
        let partial: Bool
        let messageSource: String
        let messageSurface: String
        let sessionsPath: URL
        let sessionKind: ChatThreadKind
        let path: URL
        let persistedAt: Date
        let createdAt: String
        var record: [String: JSONValue] = [:]
        var metadata: [String: JSONValue] = [:]
        var outcomeObservation: ResponseOutcomeObservationV2?
        var originProvenance: ChatMessageOrigin? { role == "user" ? turn.origin : nil }
    }

    static func lastMessageID(at path: URL) throws -> String? {
        func says(_ line: StandingTranscript.Line) -> Bool { line.row != nil || line.isUnread }
        return try StandingTranscripts.end(StandingTranscripts.session(path), at: path, enough: { $0.lines.contains(where: says) })
            .value?.lines.last(where: says)?.row?.row.identity
    }

    public func lastMessageID(sessionId: String) throws -> String? {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        return try Self.lastMessageID(at: DataRootPaths.liveTranscript(safe, in: dataRoot))
    }

}
