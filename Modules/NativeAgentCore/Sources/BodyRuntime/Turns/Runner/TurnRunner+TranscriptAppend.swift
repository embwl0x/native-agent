import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import DeskCore
import MindCore
import NativeAgentShared
import ProviderRouting
import MacNerves
// Blueprint: | `TurnRunner+TranscriptAppend.swift` | Compose transcript rows, stamp provenance, commit under lock and publish |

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
        let sessionsPath = dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("sessions.json")
        let sessions = try SessionConversation(rows: partial ? [] : ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath))
        let sessionKind: ChatThreadKind
        if turn.rows.ownedSessionID == sessionId, let declared = turn.rows.threadKind {
            sessionKind = declared
        } else {
            sessionKind = sessions.kind(sessionId) ?? turn.rows.threadKind
                ?? ChatThreadKind.inferred(fromSource: messageSource)
        }
        let path = dataRoot
            .appendingPathComponent("chat", isDirectory: true)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
        let persistedAt = clock()
        let createdAt = role == "user"
            ? turn.rows.importedMessageCreatedAt ?? NativeTimestampFormat.fractionalZulu(persistedAt)
            : NativeTimestampFormat.fractionalZulu(persistedAt)
        let call = TranscriptAppend(sessionId: sessionId, role: role, content: content, runId: runId,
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
        try await composeTranscriptRow(call)
        await stampTranscriptProvenance(call, outboundReply: outboundReply)
        let record = call.record
        let messageRow: JSONValue = .object(record)
        ChatSessionIndexFile.beginTranscriptIndexSync(at: path)
        defer { ChatSessionIndexFile.endTranscriptIndexSync(at: path) }
        let (appended, replacedTurnTraceID, existingUserOrigin): (Bool, String?, AfterTurnOrigin?) = try await DurableFiles.withFileLock(path) {
            try await Self.lockedTranscriptWrite(messageRow, path: path, sessionId: sessionId, role: role, content: content,
                runId: runId, agentConversationSendID: agentConversationSendID,
                agentConversationSendByPerson: agentConversationSendByPerson, awaitingConsumption: awaitingConsumption,
                answerFor: answerFor, expectedLastMessageID: expectedLastMessageID,
                canonicalAssistantCompletion: canonicalAssistantCompletion, turn: turn)
        }
        guard appended else { return existingUserOrigin }
        return await publishTranscriptRow(call, replacedTurnTraceID: replacedTurnTraceID)
    }

    private func composeTranscriptRow(_ call: TranscriptAppend) async throws {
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
        if role == "user", let attribution = turn.messageAttribution {
            metadata["attribution"] = try JSONValue.fromEncodable(attribution)
        } else if role == "assistant", canonicalAssistantCompletion || agentConversationSendID != nil || agentConversationSendByPerson {
            let author: MessageAttribution.Speaker = agentConversationSendByPerson ? .owner
                : turn.workingHelper.map { .helper(id: $0.id.uuidString) } ?? .myself
            metadata["attribution"] = try JSONValue.fromEncodable(MessageAttribution(author, relay: .init(surface: messageSurface)))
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
            metadata["terminalState"] = .string((cancelled ? TurnEngineResult.TerminalState.stopped : .failed).rawValue)
        }
        if awaitingConsumption { metadata["awaitingConsumption"] = .bool(true) }
        if let proactiveSpeechIdempotencyKey {
            metadata["proactiveSpeechIdempotencyKey"] = .string(proactiveSpeechIdempotencyKey)
        }
        if canonicalAssistantCompletion, role == "assistant" {
            metadata["completionState"] = .string(outcomeResult?.completionState == .incomplete ? "incomplete" : "completed")
        }
        if role == "assistant", outcomeObservation != nil {
            metadata["lifeReading"] = try JSONValue.fromEncodable(outcomeResult?.lifeReading ?? Experience.LifeReading())
        }
        if let agentConversationSendID { metadata["dotClientUserMessageID"] = .string(agentConversationSendID) }
        if agentConversationSendByPerson { metadata["byPerson"] = .bool(true) }
        if let answerFor { metadata["answerFor"] = .string(answerFor) }
        if let failureWork, role == "assistant" { metadata["failureWork"] = .string(failureWork) }
        if let requestedResultIntent { metadata["resultDelivery"] = requestedResultIntent }
        if !attachments.isEmpty {
            var arr: [JSONValue] = []
            for (index, a) in attachments.enumerated() {
                var item = CodexCompletionTranscriptEvidence.identityRow(for: a)
                if !partial, let utterance = a.utterance {
                    item["utterance"] = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(utterance))
                }
                if let path = a.path?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty {
                    item["path"] = .string(path)
                } else if role == "user", !a.base64.isEmpty {
                    guard let runId, NativeAgentChatSessionID.normalizedPathComponent(runId) == runId,
                          let bytes = Data(base64Encoded: a.base64) else {
                        throw ChatOrchestrationError.underlying("Couldn't save this turn's attachment for restart recovery.")
                    }
                    let path = try await Self.persistAttachment(bytes,
                        chatRoot: dataRoot.appendingPathComponent("chat"), runId: runId, index: index)
                    item["path"] = .string(path.path)
                }
                arr.append(.object(item))
            }
            metadata["attachments"] = .array(arr)
        }
        call.record = record
        call.metadata = metadata
        call.outcomeObservation = outcomeObservation
    }

    private func stampTranscriptProvenance(_ call: TranscriptAppend, outboundReply: String?) async {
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
        let originProvenance = role == "user"
            ? turn.origin
            : nil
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
            metadata["terminalState"] = .string(result.resolvedTerminalReason(dataRoot: dataRoot).state.rawValue)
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
        }
        if !metadata.isEmpty {
            record["metadata"] = .object(metadata)
        }
        call.record = record
        call.metadata = metadata
        call.originProvenance = originProvenance
    }

    private static func lockedTranscriptWrite(
        _ messageRow: JSONValue, path: URL, sessionId: String, role: String, content: String, runId: String?,
        agentConversationSendID: String?, agentConversationSendByPerson: Bool, awaitingConsumption: Bool,
        answerFor: String?, expectedLastMessageID: String?, canonicalAssistantCompletion: Bool, turn: Turn
    ) async throws -> (Bool, String?, AfterTurnOrigin?) {
        var checkedRows: [JSONValue]?
        if let answerFor {
            let bytes: Data
            do { bytes = try Data(contentsOf: path) }
            catch let error as CocoaError where error.isFileAbsent { bytes = Data() }
            let (rows, report) = DurableFiles.decodeJSONL(bytes) { value, _ -> JSONValue? in
                guard case .object(let fields) = value, let role = fields["role"]?.stringValue, !role.isEmpty else { return nil }
                if role == "assistant", let metadata = fields["metadata"], metadata != .null {
                    guard case .object(let saved) = metadata else { return nil }
                    if let id = saved["answerFor"] {
                        guard let text = id.stringValue, !text.isEmpty else { return nil }
                    }
                }
                return value
            }
            if role == "assistant", rows.contains(where: { row in
                guard case .object(let fields) = row, fields["role"] == .string("assistant"),
                      case .object(let metadata)? = fields["metadata"] else { return false }
                return metadata["answerFor"] == .string(answerFor)
            }) { return (false, nil, nil) }
            guard report.isClean else {
                throw ChatOrchestrationError.underlying("The reply transcript needs repair before an answer can be appended.")
            }
            checkedRows = rows
        }
        if let sendID = agentConversationSendID {
            let (rows, report) = try await DurableFiles.readJSONLReporting(path)
            guard report.isClean else { throw ChatOrchestrationError.underlying("The contact send's transcript needs repair.") }
            let matches = rows.filter { row in
                guard case .object(let fields) = row, case .object(let metadata)? = fields["metadata"] else { return false }
                return metadata["dotClientUserMessageID"] == .string(sendID)
            }
            if !matches.isEmpty {
                guard matches.count == 1, case .object(let row) = matches[0], row["role"] == .string("assistant"),
                      row["content"] == .string(content), case .object(let metadata)? = row["metadata"],
                      (metadata["byPerson"] == .bool(true)) == agentConversationSendByPerson else {
                    throw ChatOrchestrationError.underlying("This send identity already has different or repeated words; repair its transcript.")
                }
                return (false, nil, nil)
            }
        }
        if role == "user", let runId {
            let rows: [JSONValue]
            if let checkedRows {
                rows = checkedRows
            } else {
                let read = try await DurableFiles.readJSONLReporting(path)
                guard read.report.isClean else {
                    throw ChatOrchestrationError.underlying("User input cannot be admitted until its transcript is repaired")
                }
                rows = read.rows
            }
            let submitted = rows.indices.filter { index in
                guard case .object(let object) = rows[index] else { return false }
                return object["role"] == .string("user")
                    && object["sessionId"] == .string(sessionId)
                    && object["runId"] == .string(runId)
            }
            if let index = submitted.first {
                guard submitted.count == 1, case .object(let row) = rows[index], row["content"] == .string(content) else {
                    throw ChatOrchestrationError
                        .underlying("This input run already has a different or repeated saved user row; repair its transcript before resuming")
                }
                guard let origin = try Self.afterTurnOrigin(in: rows, sessionId: sessionId, runId: runId) else {
                    throw ChatOrchestrationError.underlying("The saved input has no readable row identity; repair its transcript before resuming")
                }
                if !awaitingConsumption, case .object(let saved)? = row["metadata"], saved["awaitingConsumption"] != nil {
                    try Self.clearQueueMarker(in: rows, index: index, at: path)
                }
                return (false, nil, origin)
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
            let (rows, report) = try await DurableFiles.readJSONLReporting(path)
            guard report.isClean else {
                throw ChatOrchestrationError.underlying("The conversation contains unreadable rows. Its reply was not replaced.")
            }
            let matching = rows.indices.filter { index in
                Self.messageID(in: rows[index]) == replacementID
            }
            guard matching.count == 1, let index = matching.first else {
                throw ChatOrchestrationError.underlying(
                    "regenerate replacement target must identify exactly one persisted message"
                )
            }
            guard rows[index].objectValue?["role"]?.stringValue == "assistant" else {
                throw ChatOrchestrationError.underlying(
                    "regenerate replacement target is not an assistant message"
                )
            }
            let ownRetryReceipt: (JSONValue) -> Bool = { row in
                guard let runId, !runId.isEmpty,
                      case .object(let object) = row,
                      object["role"] == .string("tool"),
                      object["runId"] == .string(runId),
                      object["sessionId"] == .string(sessionId),
                      case .string(let rowID)? = object["id"], !rowID.isEmpty,
                      case .object(let metadata)? = object["metadata"],
                      case .string(let toolName)? = metadata["toolName"], !toolName.isEmpty,
                      case .string(let kind)? = metadata["kind"]
                else { return false }
                return kind == ChatTranscriptToolMessageKind.toolUse
                    || kind == ChatTranscriptToolMessageKind.approvalPending
                    || kind == InlineInteractionWire.transcriptKind
            }
            let place = rows[(index + 1)...].firstIndex { !ownRetryReceipt($0) } ?? rows.endIndex
            let priorTurnTraceID = Self.messageTurnTraceID(in: rows[index])
            let answered = rows[index].objectValue
            var replacement = messageRow
            if let question = answered?["metadata"]?.objectValue?["questionRunId"]?.stringValue ?? answered?["runId"]?.stringValue,
               case .object(var fields) = messageRow {
                var metadata = fields["metadata"]?.objectValue ?? [:]
                metadata["questionRunId"] = .string(question)
                fields["metadata"] = .object(metadata)
                replacement = .object(fields)
            }
            var replaced = rows
            replaced.insert(replacement, at: place)
            replaced.remove(at: index)
            try ContactThread.replace(replaced, to: path)
            ChatTranscriptLineCountCache.shared.record(count: replaced.count, at: path)
            return (true, priorTurnTraceID, nil)
        } else {
            let priorCount = try ChatTranscriptLineCountCache.shared.count(
                at: path,
                recount: Self.countJSONLLines(at:)
            )
            try await ContactThread.append(messageRow, to: path)
            ChatTranscriptLineCountCache.shared.record(count: priorCount + 1, at: path)
            return (true, nil, nil)
        }
    }

    private func publishTranscriptRow(_ call: TranscriptAppend, replacedTurnTraceID: String?) async -> AfterTurnOrigin? {
        let (sessionId, role, content, runId) = (call.sessionId, call.role, call.content, call.runId)
        let (source, messageId, turn, onNotice) = (call.source, call.messageId, call.turn, call.onNotice)
        let (recalledMemoryIds, mechanicalRow, safeSessionId, partial) = (call.recalledMemoryIds, call.mechanicalRow, call.safeSessionId, call.partial)
        let (messageSource, sessionsPath, path, persistedAt) = (call.messageSource, call.sessionsPath, call.path, call.persistedAt)
        let (createdAt, metadata, originProvenance) = (call.createdAt, call.metadata, call.originProvenance)
        ChatHistoryIndex.absorb(path, dataRoot: dataRoot)
        if role == "user" {
            do {
                _ = try await OutcomeFeedbackStore(
                    dataRoot: dataRoot,
                    clock: { persistedAt }
                ).recordConversationContinuation(
                    sessionID: safeSessionId,
                    reactionMessageID: messageId
                )
            } catch {
                nativeLog("OutcomeFeedbackStore: continuation receipt failed: \(error)")
            }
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
                stamp: TranscriptRowStamp.of(id: messageId, role: role, metadata: metadata, rowSource: partial ? nil : messageSource),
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
            sender: role == "user" ? TurnEnvelope.fromPersistedMetadata(metadata["envelope"])?.otherSender : nil,
            recalledMemoryIds: recalledMemoryIds,
            mechanicalRow: mechanicalRow
        ) }
        return role == "user" ? AfterTurnOrigin(sessionId: sessionId, runId: runId,
            messageId: messageId, occurredAt: persistedAt, userMessage: content, attribution: turn.messageAttribution) : nil
    }

    final class TranscriptAppend {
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
        var originProvenance: ChatMessageOrigin?

        init(
            sessionId: String, role: String, content: String, runId: String?, attachments: [MultimodalAttachment],
            persona: String?, source: String, recalledMemoryIds: [String], canonicalAssistantCompletion: Bool,
            outcomeResult: TurnEngineResult?, outcomeContext: TurnContext?, outcomeTurnID: String?,
            responseOutcomeStatus: String?, responseFailure: String?, providerRefusal: Bool,
            providerRefusalDraft: Bool, failureWork: String?, mechanicalRow: CognitiveMechanicalRowKind?,
            requestedResultIntent: JSONValue?, agentConversationSendID: String?, agentConversationSendByPerson: Bool,
            answerFor: String?, proactiveSpeechIdempotencyKey: String?, awaitingConsumption: Bool, messageId: String,
            onNotice: (@Sendable (String, String) async -> Void)?, turn: Turn, safeSessionId: String, partial: Bool,
            messageSource: String, messageSurface: String, sessionsPath: URL, sessionKind: ChatThreadKind, path: URL,
            persistedAt: Date, createdAt: String
        ) {
            self.sessionId = sessionId
            self.role = role
            self.content = content
            self.runId = runId
            self.attachments = attachments
            self.persona = persona
            self.source = source
            self.recalledMemoryIds = recalledMemoryIds
            self.canonicalAssistantCompletion = canonicalAssistantCompletion
            self.outcomeResult = outcomeResult
            self.outcomeContext = outcomeContext
            self.outcomeTurnID = outcomeTurnID
            self.responseOutcomeStatus = responseOutcomeStatus
            self.responseFailure = responseFailure
            self.providerRefusal = providerRefusal
            self.providerRefusalDraft = providerRefusalDraft
            self.failureWork = failureWork
            self.mechanicalRow = mechanicalRow
            self.requestedResultIntent = requestedResultIntent
            self.agentConversationSendID = agentConversationSendID
            self.agentConversationSendByPerson = agentConversationSendByPerson
            self.answerFor = answerFor
            self.proactiveSpeechIdempotencyKey = proactiveSpeechIdempotencyKey
            self.awaitingConsumption = awaitingConsumption
            self.messageId = messageId
            self.onNotice = onNotice
            self.turn = turn
            self.safeSessionId = safeSessionId
            self.partial = partial
            self.messageSource = messageSource
            self.messageSurface = messageSurface
            self.sessionsPath = sessionsPath
            self.sessionKind = sessionKind
            self.path = path
            self.persistedAt = persistedAt
            self.createdAt = createdAt
        }
    }

    static func lastMessageID(at path: URL) throws -> String? {
        guard let tail = try DurableFiles.tailPhysicalLines(path, limit: 2048, maxBytes: 1024 * 1024),
              let line = tail.lines.dropFirst(tail.leadingFragment ? 1 : 0).last(where: {
                  String(data: $0, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true
              }),
              String(data: line, encoding: .utf8) != nil,
              let last = try? JSONValue.parse(line) else { return nil }
        return messageID(in: last)
    }

    public func lastMessageID(sessionId: String) throws -> String? {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        return try Self.lastMessageID(at: dataRoot.appendingPathComponent("chat/messages/\(safe).jsonl"))
    }

    private static func messageID(in row: JSONValue) -> String? {
        guard case .object(let object) = row else { return nil }
        if case .string(let id)? = object["id"] { return id }
        if case .string(let id)? = object["message_id"] { return id }
        return nil
    }

    private static func messageTurnTraceID(in row: JSONValue) -> String? {
        guard case .object(let object) = row,
              case .object(let metadata)? = object["metadata"],
              case .string(let raw)? = metadata["turnTraceId"]
        else { return nil }
        return OutcomeTraceIdentity.normalized(raw)
    }
}
