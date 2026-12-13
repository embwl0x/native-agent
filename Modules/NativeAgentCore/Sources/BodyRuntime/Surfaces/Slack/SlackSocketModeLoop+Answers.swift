import Foundation
import NativeAgentCore
import SenseCore
import MindCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `SlackSocketModeLoop+Answers.swift` | Claimed Slack ingress, prepared answers and durable delivery settlement. |

extension SlackSocketModeLoop {
    func spawnInboundHandling(_ inbound: SlackInboundMessage) async {
        await deliveryJournal.startHandler(eventId: inbound.eventId) {
            _ = await handleClaimedInbound(inbound)
        }
    }

    @discardableResult
    func handleDurableInbound(_ inbound: SlackInboundMessage) async -> Bool {
        guard await deliveryJournal.acquireHandler(eventId: inbound.eventId) else { return false }
        let delivered = await handleClaimedInbound(inbound)
        await deliveryJournal.releaseHandler(eventId: inbound.eventId)
        return delivered
    }

    func handleClaimedInbound(_ received: SlackInboundMessage) async -> Bool {
        do {
            let claim = try await deliveryJournal.claim(received)
            guard case .claimed(let record) = claim else { return true }
            let inbound = record.inbound
            if record.phase == .generating || record.phase == .outcomeUnknown,
               let session = record.assistantSessionId, let run = record.assistantRunId,
               try await settleSilentInbound(inbound, sessionId: session, runId: run) { return true }
            let ready: SlackInboundDeliveryRecord
            switch try await prepareClaimedInbound(record, inbound: inbound) {
            case .finished(let delivered): return delivered
            case .ready(let record): ready = record
            }
            if ready.phase == .dispatching || ready.phase == .outcomeUnknown {
                return await reconcileDurableReply(ready)
            }
            if ready.phase == .claimed {
                return try await generateClaimedReply(ready, inbound: inbound)
            }
            return try await deliverPreparedInbound(ready, inbound: inbound)
        } catch is CancellationError {
            return false
        } catch let error as URLError where error.code == .cancelled && Task.isCancelled {
            return false
        } catch {
            await recordError(context: "inbound_delivery_journal", error: error, inbound: received)
            return false
        }
    }

    private enum InboundPreparation {
        case ready(SlackInboundDeliveryRecord)
        case finished(Bool)
    }

    private func prepareClaimedInbound(_ record: SlackInboundDeliveryRecord, inbound: SlackInboundMessage) async throws -> InboundPreparation {
        var record = record
        if try await deliveryJournal.claimBotEvent(eventId: inbound.eventId) {
            do { try await botEventIntake(inbound.channelId, inbound.text, inbound.userId, inbound.eventId) }
            catch is CancellationError { throw CancellationError() }
            catch { await recordError(context: "bot_event_intake", error: error, inbound: inbound) }
        }
        if record.phase == .claimed, record.resolvedRetryInbound == nil,
           inbound.text.trimmingCharacters(in: .whitespacesAndNewlines) == "/retry" {
            if let interrupted = try await deliveryJournal.retryInterruptedGeneration(for: inbound) {
                record = interrupted
            } else {
                record = try await deliveryJournal.prepare(eventId: inbound.eventId,
                    reply: .make(text: "There's no interrupted message to retry. Use /retry resend for a saved answer.", uploads: []))
            }
        }
        if record.phase == .claimed, inbound.text.trimmingCharacters(in: .whitespacesAndNewlines) == "/retry resend" {
            if let saved = try await deliveryJournal.retrySavedReply(for: inbound) {
                return .finished(await handleDurableInbound(saved.inbound))
            }
            record = try await deliveryJournal.prepare(eventId: inbound.eventId,
                reply: .make(text: "There's no saved answer waiting to be delivered.", uploads: []))
        }
        if record.phase == .generating || record.phase == .outcomeUnknown && record.prepared == nil {
            guard let session = record.assistantSessionId, let run = record.assistantRunId else {
                throw SlackInboundJournalError.malformed
            }
            if let response = try await TurnRunner.savedReply(dataRoot: dataRoot, sessionId: session, runId: run) {
                record = try await deliveryJournal.prepare(
                    eventId: inbound.eventId,
                    reply: Self.preparedReply(text: Self.replyText(response), attachments: response.attachments ?? [])
                )
            } else {
                guard !ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).contains(where: {
                    $0.sessionId == session && $0.runId == run
                }) else { return .finished(false) }
                await settle { [record] in
                    do {
                        try await TurnRunner.settleReplyCheckpoint(dataRoot: dataRoot,
                            sessionId: session, runId: run, verdict: "let_go", route: "slack")
                        let detail = "Generation interrupted without a saved answer. Check any tool effects before explicitly running /retry."
                        _ = try await deliveryJournal.interruptGeneration(eventId: inbound.eventId, detail: detail)
                        await recordError(context: "generation_interrupted", error: SlackSocketModeError.api(detail), inbound: inbound)
                        let notice = noticeSink(for: inbound, preview: replyPreview(for: inbound, sessionId: session))
                        await notice(.notice(kind: "generation_interrupted", text: detail))
                    } catch { await recordError(context: "generation_interrupted", error: error, inbound: inbound) }
                }
                return .finished(false)
            }
        }
        return .ready(record)
    }

    private func generateClaimedReply(_ record: SlackInboundDeliveryRecord, inbound: SlackInboundMessage) async throws -> Bool {
        var record = record
        let hydration = await hydratingAttachments(record.resolvedRetryInbound ?? inbound)
        guard !Task.isCancelled else { return false }
        let hydrated = hydration.inbound
        guard hydration.notice != nil || !hydrated.text.isEmpty || !hydrated.attachments.isEmpty else {
            await recordError(
                context: "download_inbound_file",
                error: SlackSocketModeError.api("no supported Slack attachment could be read"),
                inbound: inbound
            )
            return false
        }
        let sessionId: String
        if let held = record.assistantSessionId { sessionId = held }
        else { sessionId = try await SlackSessionStore(dataRoot: dataRoot).activeSessionId(for: inbound) }
        let runId = record.assistantRunId ?? UUID().uuidString
        let turn = try TurnAdmission.registerStop(Turn(dataRoot: dataRoot, run: runId, session: sessionId), sessionID: sessionId)
        defer { TurnAdmission.releaseStop(turn) }
        let handler = SlackHandler(turn: turn)
        record = try await deliveryJournal.beginGeneration(eventId: inbound.eventId, runId: runId, sessionId: sessionId)
        var arrived: [String: JSONValue] = ["text": .string(inbound.text), "channel_id": .string(inbound.channelId),
            "message_id": .string(inbound.ts), "user_id": .string(inbound.userId),
            "session_id": .string(sessionId), "turn_id": .string(turn.id), "run_id": .string(runId)]
        if let thread = inbound.replyThreadTs { arrived["thread_ts"] = .string(thread) }
        if !config.ingressPolicy.allowedUserIds.contains(inbound.userId) { arrived["agent"] = .string("slack:" + inbound.userId) }
        AbilityStore(dataRoot: dataRoot).signal("message.arrived:slack", arrived)
        let reply: SlackSocketModeReply
        var failedBeforeAnswer = false
        do {
            reply = try await TurnTraceContext.$turnId.withValue(turn.id) {
                try await attachmentAwareReply(hydration, original: inbound, sessionId: sessionId, handler: handler)
            }
        } catch {
            let stop = ChatCancelFlag.stop(on: turn)
            if error is CancellationError, ChatCancelFlag.interruptedForRestart(stop) { return false }
            guard !Task.isCancelled else { return false }
            await recordError(context: "chat_handler", error: error, inbound: inbound)
            let detail = error is SlackSessionStorageError
                ? "Slack conversation storage needs repair before this message can be answered. Existing conversation bindings were preserved."
                : ProviderRecoveryPolicy.userMessage(error) ?? "Couldn't finish the reply."
            var words = ""
            var ending = error is CancellationError && ChatCancelFlag.hasStopIntent(stop) ? "Stopped." : detail
            do {
                if let saved = try await TurnRunner.savedReply(dataRoot: dataRoot, sessionId: sessionId,
                    runId: runId), saved.terminalState == .failed || saved.terminalState == .stopped {
                    words = saved.output
                    if saved.terminalState == .stopped { ending = "Stopped." }
                }
            } catch { await recordError(context: "saved_partial_read", error: error, inbound: inbound) }
            failedBeforeAnswer = words.isEmpty
            reply = SlackSocketModeReply(text: (hydration.notice.map { $0 + "\n\n" } ?? "")
                + [words, ending].filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
        if let readBy = reply.readBy {
            _ = try await deliveryJournal.markSteered(eventId: inbound.eventId, turnID: readBy)
            await recordReceipt(inbound: inbound)
            return true
        }
        let prepared = Self.preparedReply(text: reply.text, attachments: reply.attachments)
        guard !prepared.text.isEmpty || !prepared.uploads.isEmpty else {
            if try await settleSilentInbound(inbound, sessionId: sessionId, runId: runId) { return true }
            await recordError(context: "empty_reply", error: SlackSocketModeError.api("chat returned empty reply"), inbound: inbound)
            return false
        }
        record = try await deliveryJournal.prepare(
            eventId: inbound.eventId,
            reply: prepared,
            failedBeforeAnswer: failedBeforeAnswer
        )
        return try await deliverPreparedInbound(record, inbound: inbound)
    }

    private func deliverPreparedInbound(_ record: SlackInboundDeliveryRecord, inbound: SlackInboundMessage) async throws -> Bool {
        var record = record
        guard let prepared = record.prepared else { throw SlackInboundJournalError.malformed }
        guard record.lastRejection?.preparedFingerprint != prepared.fingerprint else { return false }
        guard !Task.isCancelled else { return false }
        let pendingUploads = prepared.uploads.dropFirst(record.confirmedUploadCount ?? 0)
        guard pendingUploads.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            _ = try await deliveryJournal.retryPrepared(eventId: inbound.eventId, detail: "prepared Slack image is no longer available")
            await recordError(
                context: "prepared_reply_artifact_missing",
                error: SlackSocketModeError.api("prepared Slack image is no longer available"),
                inbound: inbound
            )
            return false
        }
        guard !config.botToken.isEmpty else { throw SlackSocketModeError.api("Slack reply token is unavailable") }
        let uploads = try pendingUploads.map { upload in
            let data = try Data(contentsOf: URL(fileURLWithPath: upload.path))
            guard !data.isEmpty else {
                throw SlackSocketModeError.api("Prepared Slack image is empty")
            }
            return (upload, data)
        }
        let authorizeDelivery: @Sendable () throws -> Void = {
            try Task.checkCancellation()
            try requireReplyAuthorization(for: inbound)
        }
        let beginDispatch: @Sendable () async throws -> Void = {
            try authorizeDelivery()
            _ = try await deliveryJournal.beginDispatch(eventId: inbound.eventId)
            do { try authorizeDelivery() }
            catch {
                _ = try await deliveryJournal.retryPrepared(eventId: inbound.eventId, detail: "Slack reply paused before dispatch")
                throw error
            }
        }
        let parts = TurnSecretRedactor.redactSlackTokens(in: prepared.textParts)
        for (index, part) in parts.enumerated().dropFirst(record.confirmedTextCount) {
            guard !Task.isCancelled else { return false }
            if record.previewCreationUnknown == true, record.previewMessageTs == nil {
                return await recordUnknownDelivery(inbound, detail: "Live reply creation is unconfirmed; no second reply was posted")
            }
            var input: [String: JSONValue] = [
                "channel": .string(inbound.channelId),
                "text": .string(part),
                "metadata": Self.deliveryMetadata(eventId: inbound.eventId, fingerprint: prepared.partFingerprint(index)),
            ]
            if index == 0, let run = record.assistantRunId, let id = UUID(uuidString: run) { input["client_msg_id"] = .string(id.uuidString) }
            if let threadTs = inbound.replyThreadTs { input["thread_ts"] = .string(threadTs) }
            guard try CodexCompletionReadout.permitsDelivery(sessionId: record.assistantSessionId,
                runId: record.assistantRunId, configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot),
                dataRoot: dataRoot) else { return false }
            let posted: JSONValue
            do {
                posted = try await SlackWebAPI.postMessage(input: input, dataRoot: dataRoot,
                    tokenOverride: config.botToken,
                    updatingMessageTs: index == 0 && record.failedBeforeAnswer != true ? record.previewMessageTs : nil,
                    beforeDispatch: beginDispatch)
            } catch {
                return try await recordDispatchFailure(inbound, error: error)
            }
            guard Self.envelopeOK(posted) else {
                if try SlackWebAPI.isProvenMessageRejection(posted) {
                    let fields = posted.objectValue
                    let reason = fields?["error"]?.stringValue ?? fields?["response"]?.objectValue?["error"]?.stringValue ?? ""
                    _ = try await deliveryJournal.retryPrepared(eventId: inbound.eventId,
                        detail: "Reply rejected before acceptance: \(reason). Use /retry resend to deliver the saved answer.",
                        rejectionReason: reason)
                    await recordError(context: "post_reply", error: SlackSocketModeError.api(String(describing: posted)), inbound: inbound)
                    return false
                }
                return await recordUnknownDelivery(inbound, detail: "Slack returned an ambiguous reply failure")
            }
            if try SlackWebAPI.hasTruncationWarning(posted) {
                return await settleUnconfirmedReply(record, detail: "Slack truncated reply part \(index + 1); complete delivery is unconfirmed. "
                    + "Inspect the post before requesting a resend.")
            }
            guard let timestamp = posted.objectValue?["response"]?.objectValue?["ts"]?.stringValue,
                  !timestamp.isEmpty else {
                return await recordUnknownDelivery(inbound, detail: "Slack reply acceptance has no message timestamp")
            }
            record = try await deliveryJournal.confirmReplyPart(eventId: inbound.eventId, isText: true)
        }
        for (upload, data) in uploads {
            guard try CodexCompletionReadout.permitsDelivery(sessionId: record.assistantSessionId,
                runId: record.assistantRunId, configRoot: InstallPaths.current.bridgeConfigRoot(dataRoot: dataRoot),
                dataRoot: dataRoot) else { return false }
            do {
                let uploaded = try await SlackWebAPI.uploadFile(upload, data: data,
                    channel: inbound.channelId, threadTs: inbound.replyThreadTs,
                    dataRoot: dataRoot, tokenOverride: config.botToken,
                    authorizeUpload: authorizeDelivery, beforeShare: beginDispatch)
                guard Self.envelopeOK(uploaded) else {
                    throw SlackSocketModeError.api(uploaded.objectValue?["error"]?.stringValue
                        ?? "Slack did not confirm image upload and sharing")
                }
            } catch {
                return try await recordDispatchFailure(inbound, error: error)
            }
            record = try await deliveryJournal.confirmReplyPart(eventId: inbound.eventId, isText: false)
        }
        let delivered = try await deliveryJournal.markDelivered(eventId: inbound.eventId)
        await recordReceipt(inbound: inbound)
        await writeState([
            "lastDeliveryOutcome": .string("delivered"),
            "lastDeliveryOutcomeEventId": .string(inbound.eventId),
            "lastDeliveryOutcomeDetail": .null,
        ])
        await settleRecordedDelivery(sessionId: delivered.assistantSessionId, runId: delivered.assistantRunId,
            verdict: Self.replyVerdict(delivered), inbound: inbound)
        return true
    }

    private func recordDispatchFailure(_ inbound: SlackInboundMessage, error: Error) async throws -> Bool {
        guard try await deliveryJournal.record(eventId: inbound.eventId)?.phase == .dispatching else { throw error }
        return await recordUnknownDelivery(inbound, detail: "Reply dispatch outcome is unknown: \(Self.redact(String(describing: error)))")
    }

    func settleSilentInbound(_ inbound: SlackInboundMessage, sessionId: String, runId: String) async throws -> Bool {
        guard let turnID = try TurnRunner.silentTurn(
            dataRoot: dataRoot, sessionId: sessionId, runId: runId) else { return false }
        _ = try await deliveryJournal.markSilent(eventId: inbound.eventId, turnID: turnID)
        await recordReceipt(inbound: inbound)
        return true
    }

    func generateReply(
        _ inbound: SlackInboundMessage, attachmentNotice: String?, sessionId: String, handler: SlackHandler
    ) async throws -> SlackSocketModeReply {
        if let progressChatHandler {
            return try await progressChatHandler(inbound, attachmentNotice, sessionId, handler)
        }
        throw SlackSocketModeError.api("no Slack chat handler configured")
    }


    func recordUnknownDelivery(_ inbound: SlackInboundMessage, detail: String) async -> Bool {
        do {
            _ = try await deliveryJournal.markOutcomeUnknown(eventId: inbound.eventId, detail: detail)
        } catch {
            await recordError(context: "inbound_delivery_journal", error: error, inbound: inbound)
        }
        await writeState([
            "lastDeliveryOutcome": .string("outcome_unknown"),
            "lastDeliveryOutcomeEventId": .string(inbound.eventId),
            "lastDeliveryOutcomeDetail": .string(detail),
        ])
        await recordError(context: "reply_outcome_unknown", error: SlackSocketModeError.api(detail), inbound: inbound)
        do {
            guard let record = try await deliveryJournal.record(eventId: inbound.eventId) else { return false }
            return await reconcileDurableReply(record)
        } catch { return false }
    }

    func reconcileDurableReply(_ record: SlackInboundDeliveryRecord) async -> Bool {
        let inbound = record.inbound
        guard let prepared = record.prepared, let botUserId = config.botUserId, !botUserId.isEmpty else {
            return await settleUnconfirmedReply(record, detail: "Cannot reconcile reply without its prepared artifact and bot identity")
        }
        let nextPart = record.confirmedTextCount
        guard !prepared.textParts.dropFirst(nextPart).isEmpty else {
            return await settleUnconfirmedReply(record, detail: "Text reply accepted; image completion is unconfirmed")
        }
        var params: [String: String] = [
            "channel": inbound.channelId,
            "oldest": inbound.ts,
            "inclusive": "false",
            "include_all_metadata": "true",
            "limit": "100",
        ]
        let method: String
        if let threadTs = inbound.replyThreadTs {
            method = "conversations.replies"
            params["ts"] = threadTs
        } else {
            method = "conversations.history"
        }
        do {
            let response = try await slackAPI(method: method, params: params)
            guard Self.hasUniqueAcceptedReply(
                response: response,
                inbound: inbound,
                fingerprint: prepared.partFingerprint(nextPart),
                botUserId: botUserId
            ) else {
                return await settleUnconfirmedReply(record, detail: "Slack history does not uniquely prove acceptance")
            }
            _ = try await deliveryJournal.confirmReplyPart(eventId: inbound.eventId, isText: true)
            await recordReceipt(inbound: inbound)
            return await handleClaimedInbound(inbound)
        } catch {
            guard !Task.isCancelled else { return false }
            return await settleUnconfirmedReply(record, detail: "Slack reply reconciliation unavailable: \(Self.redact(String(describing: error)))")
        }
    }

    func settleUnconfirmedReply(_ record: SlackInboundDeliveryRecord, detail: String) async -> Bool {
        do {
            _ = try await deliveryJournal.markOutcomeUnknown(eventId: record.inbound.eventId, detail: detail)
            _ = try await deliveryJournal.settleUnconfirmed(eventId: record.inbound.eventId)
            await recordError(context: "reply_sent_unconfirmed", error: SlackSocketModeError.api(detail), inbound: record.inbound)
            await settleRecordedDelivery(sessionId: record.assistantSessionId, runId: record.assistantRunId,
                verdict: "sent_unconfirmed", inbound: record.inbound)
            return true
        } catch {
            await recordError(context: "inbound_delivery_journal", error: error, inbound: record.inbound)
            return false
        }
    }

    static func deliveryMetadata(eventId: String, fingerprint: String) -> JSONValue {
        .object([
            "event_type": .string("nativeagent_reply"),
            "event_payload": .object([
                "event_id": .string(eventId),
                "fingerprint": .string(fingerprint),
            ]),
        ])
    }

    static func hasUniqueAcceptedReply(
        response: [String: JSONValue],
        inbound: SlackInboundMessage,
        fingerprint: String,
        botUserId: String
    ) -> Bool {
        guard response["ok"]?.boolValue == true,
              response["has_more"]?.boolValue == false,
              response["is_limited"]?.boolValue != true,
              response["response_metadata"]?.objectValue?["next_cursor"]?.stringValue?.isEmpty != false,
              case .array(let messages)? = response["messages"] else { return false }
        var matches = 0
        for raw in messages {
            guard let message = raw.objectValue else { return false }
            guard let metadata = message["metadata"]?.objectValue,
                  metadata["event_type"]?.stringValue == "nativeagent_reply",
                  let payload = metadata["event_payload"]?.objectValue,
                  payload["event_id"]?.stringValue == inbound.eventId else { continue }
            guard payload["fingerprint"]?.stringValue == fingerprint else { continue }
            guard message["user"]?.stringValue == botUserId,
                  let ts = message["ts"]?.stringValue, !ts.isEmpty else { return false }
            let thread = message["thread_ts"]?.stringValue
            if let expected = inbound.replyThreadTs {
                guard thread == expected else { return false }
            } else if let thread, thread != ts {
                return false
            }
            matches += 1
        }
        return matches == 1
    }

    static func envelopeOK(_ value: JSONValue) -> Bool {
        JSONValue.boolOrFalse(value.objectValue?["ok"])
    }
}
