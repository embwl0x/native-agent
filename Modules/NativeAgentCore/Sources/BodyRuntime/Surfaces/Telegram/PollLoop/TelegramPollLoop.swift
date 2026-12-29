import SenseCore
import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore

// Blueprint: | `TelegramPollLoop.swift` | Durable admission; admitted generation never replays from missing output; `tickOutcome` reconciles and processes durable claims before polling and processing new updates |


public struct TelegramPollLoop: LoopRunner {
    public let loopId: String = "telegram_poll"
    public let wake: OrganWake
    let token: String
    let allowedChatIds: Set<Int64>
    let allowedUserIds: Set<Int64>
    let requireMention: Bool
    let bot: TelegramBot
    let longPollSession = TelegramLongPollSession()
    public var lastSuccessfulPollAt: Date? { get async { await longPollSession.lastSuccessfulPollAt } }
    let dataRoot: URL
    let partFace: PartFaces.Call

    public enum InboundAuthorizationDecision: Equatable, Sendable {
        case allowed
        case allowlistEmpty
        case notAllowlisted
    }

    public static func inboundAuthorizationDecision(
        allowedChatIds: Set<Int64>,
        allowedUserIds: Set<Int64>,
        chatId: Int,
        fromUserId: Int?
    ) -> InboundAuthorizationDecision {
        guard !allowedChatIds.isEmpty || !allowedUserIds.isEmpty else {
            return .allowlistEmpty
        }
        guard allowedChatIds.contains(Int64(chatId))
                || fromUserId.map({ allowedUserIds.contains(Int64($0)) }) == true
        else {
            return .notAllowlisted
        }
        return .allowed
    }

    static func controlAuthorizationDecision(
        allowedChatIds: Set<Int64>, allowedUserIds: Set<Int64>, chatId: Int, fromUserId: Int?
    ) -> InboundAuthorizationDecision {
        let admission = inboundAuthorizationDecision(allowedChatIds: allowedChatIds, allowedUserIds: allowedUserIds,
            chatId: chatId, fromUserId: fromUserId)
        guard admission == .allowed else { return admission }
        guard let fromUserId,
              allowedUserIds.contains(Int64(fromUserId)) || (chatId > 0 && chatId == fromUserId) else { return .notAllowlisted }
        return .allowed
    }

    static func mentionedUsernames(in text: String, entities: JSONValue?) -> [String] {
        guard case .array(let entities)? = entities else { return [] }
        let source = text as NSString
        return entities.compactMap { entity in
            guard case .object(let fields) = entity,
                  fields["type"]?.stringValue == "mention",
                  let offset = (fields["offset"]?.integerValue.flatMap(Int.init(exactly:)) ?? fields["offset"]?.stringValue.flatMap(Int.init)),
                  let length = (fields["length"]?.integerValue.flatMap(Int.init(exactly:)) ?? fields["length"]?.stringValue.flatMap(Int.init)),
                  offset >= 0, length > 1, offset <= source.length,
                  length <= source.length - offset else { return nil }
            let mention = source.substring(with: NSRange(location: offset, length: length))
            let username = mention.dropFirst()
            guard mention.first == "@", username.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
            }) else { return nil }
            return username.lowercased()
        }
    }
    let offsetURL: URL
    var botIdentity: String { String(token.prefix { $0 != ":" }) }
    let approvalHandler: (any TelegramApprovalHandling)?
    let attachmentChatHandler: TelegramProgressChatHandlerWithAttachments?
    let mediaDownloader = TelegramMediaDownloader()
    let hearsVoice: Bool
    let openings: HeldOpenings?
    actor VoicePermissionNotice {
        var sent = false
        func setSent(_ value: Bool) { sent = value }
    }
    let voicePermissionNotice = VoicePermissionNotice()
    let onCapabilityDenied: (@Sendable (String) async -> Void)?
    let turnCoordinator: TelegramTurns
    let revokeDriverControl: @Sendable () async -> Void
    let turnCardLedger: TelegramTurnCardLedger
    let turnCardRestartRepairer: TelegramTurnCardRestartRepairer
    let pollBackoff: TelegramExponentialBackoff
    let commandMenuBackoff: TelegramExponentialBackoff

    public init(
        interval: TimeInterval = 2,
        token: String,
        revokeDriverControl: @escaping @Sendable () async -> Void,
        allowedChatIds: Set<Int64> = [],
        allowedUserIds: Set<Int64> = [],
        requireMention: Bool = false,
        bot: TelegramBot = TelegramBot(),
        dataRoot: URL,
        partFace: @escaping PartFaces.Call = { _, _, _ in
            .failure(.init(code: "unavailable", message: "The originating Telegram app door is not bound."))
        },
        approvalHandler: (any TelegramApprovalHandling)? = nil,
        attachmentChatHandler: TelegramProgressChatHandlerWithAttachments? = nil,
        hearsVoice: Bool = true,
        openings: HeldOpenings? = nil,
        onCapabilityDenied: (@Sendable (String) async -> Void)? = nil,
        turnCoordinator: TelegramTurns = .shared
    ) {
        self.wake = .every(interval)
        self.token = token
        self.revokeDriverControl = revokeDriverControl
        self.allowedChatIds = allowedChatIds
        self.allowedUserIds = allowedUserIds
        self.requireMention = requireMention
        self.bot = bot
        self.dataRoot = dataRoot
        self.partFace = partFace
        self.offsetURL = dataRoot.appendingPathComponent("telegram/bots", isDirectory: true)
            .appendingPathComponent(Self.botStorageIdentity(token), isDirectory: true)
            .appendingPathComponent("last_offset.json")
        let cardLedger = TelegramTurnCardLedger(
            fileURL: dataRoot
                .appendingPathComponent("telegram", isDirectory: true)
                .appendingPathComponent("work_cards.json")
        )
        self.turnCardLedger = cardLedger
        self.turnCardRestartRepairer = TelegramTurnCardRestartRepairer(ledger: cardLedger)
        self.approvalHandler = approvalHandler
        self.attachmentChatHandler = attachmentChatHandler
        self.hearsVoice = hearsVoice
        self.openings = openings
        self.onCapabilityDenied = onCapabilityDenied
        self.turnCoordinator = turnCoordinator
        self.pollBackoff = TelegramExponentialBackoff()
        self.commandMenuBackoff = TelegramExponentialBackoff(baseDelay: 5, maxDelay: 300)
    }

    public func reconcileSavedReplies() async throws {
        let inbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        for claim in try await inbox.recoverableClaims() where claim.assistantDelivery != nil {
            do { _ = try await recoverReply(claim) }
            catch is CancellationError { throw CancellationError() }
            catch { _ = await quarantineRecovery(claim, error: error) }
        }

    }

    private func quarantineRecovery(_ claim: TelegramUpdateClaim, error: Error) async -> TelegramUpdateClaim? {
        do {
            let terminal = try await TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot).transition(updateId: claim.updateId,
                from: [claim.phase, .outcomeUnknown], to: .quarantined,
                quarantineReason: TurnSecretRedactor.redactText(String(describing: error)))
            if terminal.phase == .quarantined {
                await recordError(context: "recover_update_quarantined", error: "update \(claim.updateId): \(error)")
            }
            return terminal
        } catch {
            await recordError(context: "recover_update_quarantine_failed", error: "update \(claim.updateId): \(error)")
            return nil
        }
    }

    public func recoverReply(_ response: ChatResponse, originRunId: String, destination: TelegramDestination? = nil,
                             requesterUserId: Int?, silent: Bool = false, priorVerdict: String? = nil) async throws -> String {
        guard let sessionId = response.sessionId else { throw TelegramBotError.invalidRequest }
        let runId = response.runId, reply = Self.replyText(response), files = Self.replyFiles(response)
        let inbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        let lookup = try await inbox.claims(conversation: sessionId, runs: [runId, originRunId])
        let claims = lookup.claims
        if response.isSilentCompletion {
            let claim = claims.first { $0.assistantRunId == runId && $0.assistantSessionId == sessionId }
            guard claim != nil || lookup.complete else { throw TelegramBotError.underlying(TelegramUpdateInbox.incompleteLookup) }
            if let claim {
                _ = try await inbox.transition(updateId: claim.updateId, from: [.processing, .outcomeUnknown],
                    to: .completed, noRecoverableAnswer: true)
            }
            await settleReplyCheckpoint(sessionId: sessionId, runId: runId, verdict: "completed", update: claim?.update)
            return "completed"
        }
        var savedClaim = claims.first(where: {
            ($0.assistantRunId == runId || $0.assistantRunId == originRunId || $0.assistantOriginRunId == originRunId || $0.settledAssistantRuns[runId] != nil)
                && $0.assistantSessionId == sessionId
        })
        if savedClaim == nil, let destination {
            guard lookup.complete else { throw TelegramBotError.underlying(TelegramUpdateInbox.incompleteLookup) }
            savedClaim = try await inbox.reserveReply(runId: runId, sessionId: sessionId, destination: destination,
                delivery: TelegramAssistantDeliveryState(answer: reply, files: files, silent: silent), priorVerdict: priorVerdict,
                fromUserId: requesterUserId)
        }
        guard let claim = savedClaim else { throw TelegramBotError.underlying("Saved answer has no Telegram update claim.") }
        if let reason = claim.quarantineReason { throw TelegramBotError.underlying(reason) }
        guard destination == nil || claim.update.message?.destination == destination else { throw TelegramBotError.invalidRequest }
        if let verdict = claim.replyVerdict(run: runId) {
            guard await settleReplyCheckpoint(sessionId: sessionId, runId: runId, verdict: verdict, update: claim.update) else { return "owed" }
            return verdict
        }
        guard !(await turnCoordinator.isUpdateProcessing(claim.updateId)) else { return "owed" }
        if claim.assistantRunId != runId {
            guard let prior = claim.assistantDelivery, prior.settled else { return "owed" }
            try await inbox.withAssistantDeliveryLock(updateId: claim.updateId) {
                try await inbox.prepareSuccessor(updateId: claim.updateId, runId: runId, sessionId: sessionId,
                    delivery: TelegramAssistantDeliveryState(answer: reply, files: files, silent: prior.silent ?? silent))
            }
        } else if claim.assistantDelivery == nil || claim.assistantDelivery?.isPreview == true {
            try await inbox.withAssistantDeliveryLock(updateId: claim.updateId) {
                _ = try await inbox.recordAssistantDelivery(updateId: claim.updateId,
                    delivery: TelegramAssistantDeliveryState(answer: reply, files: files, silent: silent), recovering: true)
            }
        }
        return try await recoverReply(claim)
    }

    func replyMessageID(run: String, session: String?, destination: TelegramDestination) throws -> Int? {
        let claim = try TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
            .claim(updateId: TelegramUpdateInbox.replyUpdateID(runId: run))
        guard claim.assistantRunId == run, claim.assistantSessionId == session, claim.update.message?.destination == destination,
              let delivery = claim.assistantDelivery, delivery.isDelivered else { return nil }
        return delivery.confirmedMessageIds.first
    }

    private func recoverReply(_ original: TelegramUpdateClaim) async throws -> String {
        let inbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        guard !(await turnCoordinator.isUpdateProcessing(original.updateId)) else { return "owed" }
        return try await inbox.withAssistantDeliveryLock(updateId: original.updateId) {
        let claim = try inbox.claim(updateId: original.updateId)
        if let reason = claim.quarantineReason { throw TelegramBotError.underlying(reason) }
        guard let message = claim.update.message else {
            throw TelegramBotError.underlying("""
                telegram_claim_message_missing: Saved update \(claim.updateId) has no message. Inspect its update_inbox claim \
                before attempting delivery.
                """)
        }
        guard Self.inboundAuthorizationDecision(
            allowedChatIds: allowedChatIds,
            allowedUserIds: allowedUserIds,
            chatId: message.chatId,
            fromUserId: message.fromUserId
        ) == .allowed || (claim.updateId < 0 && message.chatId > 0
            && allowedUserIds.contains(Int64(message.chatId))) else {
                throw TelegramBotError.underlying("""
                    telegram_destination_not_allowed: Saved reply destination is not allowed. Review allowed chat and user IDs in \
                    Telegram setup; do not resend to another destination.
                    """)
            }
        if let session = claim.assistantSessionId, let run = claim.assistantRunId,
           try TurnRunner.silentTurn(dataRoot: dataRoot, sessionId: session, runId: run) != nil {
            _ = try await inbox.transition(updateId: claim.updateId, from: [.processing, .outcomeUnknown],
                to: .completed, noRecoverableAnswer: true)
            await settleReplyCheckpoint(sessionId: session, runId: run, verdict: "completed", update: claim.update)
            return "completed"
        }
        var retained = try await retainedAssistantDelivery(for: claim)
        if retained == nil || retained?.isPreview == true {
            if let session = claim.assistantSessionId, let run = claim.assistantRunId,
               try ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).contains(where: { $0.sessionId == session && $0.runId == run })
                || TurnRunner.hasReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run) { return "owed" }
            let uncertain = retained?.status == .uncertainPreview
            if claim.updateId < 0, retained?.previewMessageIds?.isEmpty ?? true, !uncertain {
                guard await settleReplyCheckpoint(sessionId: claim.assistantSessionId, runId: claim.assistantRunId,
                    verdict: "failed_before_answer", update: claim.update) else { return "owed" }
                _ = try await inbox.transition(updateId: claim.updateId, from: [.processing, .outcomeUnknown],
                    to: .completed, noRecoverableAnswer: true)
                return "failed_before_answer"
            }
            let uncertainty = uncertain ? "Telegram didn't confirm the preview. " : ""
            var notice = TelegramAssistantDeliveryState(answer: uncertainty + Self.interruptedNotice(claim), files: [], silent: retained?.silent)
            notice.previewMessageIds = retained?.previewMessageIds
            retained = try await inbox.recordAssistantDelivery(updateId: claim.updateId, delivery: notice, failedBeforeAnswer: true)
        }
        guard let delivery = retained else { return "owed" }
        let phase: TelegramUpdateClaimPhase
        switch delivery.status {
        case .delivered: phase = .completed
        case .unconfirmed: phase = .sentUnconfirmed
        case .pending, .preview, .uncertainPreview:
            let driver = makeAssistantDelivery(destination: message.destination, draftKey: "telegram:update:\(claim.updateId)", turn: nil,
                errorContext: "recover_saved_reply", update: claim.update, message: message, text: nil,
                silent: delivery.silent == true)
            switch await driver.finalize(reply: delivery.reply, savedDelivery: delivery) {
            case .delivered: phase = .completed
            case .outcomeUnknown: phase = .sentUnconfirmed
            case .held, .failed: return "owed"
            }
        }
        let failedBeforeAnswer = try inbox.claim(updateId: claim.updateId).failedBeforeAnswer
        let failedNoticeDelivered = failedBeforeAnswer && phase == .completed
        let verdict = failedNoticeDelivered ? "failed_before_answer" : phase == .completed ? "completed" : "sent_unconfirmed"
        guard await settleReplyCheckpoint(sessionId: claim.assistantSessionId, runId: claim.assistantRunId,
            verdict: verdict, update: claim.update) else { return "owed" }
        _ = try await inbox.transition(updateId: claim.updateId,
            from: [.processing, .outcomeUnknown, .completed, .sentUnconfirmed], to: failedNoticeDelivered ? .failedBeforeAnswer : phase)
        await inbox.pruneTerminalClaims(dataRoot: dataRoot)
        return verdict
        }
    }

    private static func interruptedNotice(_ claim: TelegramUpdateClaim) -> String {
        if claim.updateId < 0 { return "I was cut off before I finished this, so it ends here." }
        let asked = retryOrigin(claim).flatMap { $0.isOwn ? $0.text : nil } ?? ""
        return asked.hasPrefix("/") || UserMessageIntentSignals.isControlHandoff(asked)
            ? "I was cut off on this command. Check whether it took before you send it again."
            : "I was cut off before I answered this. Some of the work may already have run; send /retry to run your message again."
    }

    static func replyText(_ response: ChatResponse) -> String {
        let ending: String
        switch response.terminalState {
        case .stopped?: ending = "Stopped."
        case .failed?: ending = response.statusDetail ?? "The reply could not be completed; try again."
        default: return response.output
        }
        return [response.output, ending].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    @discardableResult
    func settleReplyCheckpoint(sessionId: String?, runId: String?, verdict: String, update: TelegramUpdate?) async -> Bool {
        guard let sessionId, let runId else { return true }
        do {
            try await TurnRunner.settleReplyCheckpoint(dataRoot: dataRoot, sessionId: sessionId,
                runId: runId, verdict: verdict, route: "telegram")
            return true
        } catch {
            await recordError(context: "reply_checkpoint_settlement", error: String(describing: error),
                update: update, message: update?.message)
            return false
        }
    }

    public func shutdown() async {
        await approvalHandler?.stopApprovalDelivery()
        await turnCardRestartRepairer.shutdown()
        await turnCoordinator.shutdown()
        await bot.closeCommandFaces()
    }

    public func tickOutcome() async -> LoopTickOutcome {
        guard !Task.isCancelled else { return .skipped(reason: "Telegram poll cancelled") }
        await approvalHandler?.startApprovalDelivery(reconnected: false)
        guard !Task.isCancelled else { return .skipped(reason: "Telegram poll cancelled") }
        do {
            try await prepareBotIngressStorage()
        } catch {
            await recordError(context: "bot_ingress_storage", error: String(describing: error))
            return .failed(error: "Telegram bot ingress storage unavailable")
        }
        let cursor = TelegramOffsetCursor(fileURL: offsetURL)
        var offset: Int
        do {
            offset = try cursor.load()
        } catch {
            await recordError(context: "load_offset", error: String(describing: error))
            return .failed(error: "Telegram offset cursor unavailable: \(error.localizedDescription)")
        }

        let updateInbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        let recoveredClaims: [TelegramUpdateClaim]
        switch await reconcileRecoveredClaims(updateInbox: updateInbox) {
        case .proceed(let reconciled): recoveredClaims = reconciled
        case .end(let outcome): return outcome
        }

        if let acknowledged = recoveredClaims
            .filter({ $0.phase != .pending && $0.updateId >= 0 })
            .compactMap({ $0.update.nextOffset })
            .max(),
           acknowledged > offset {
            guard let advanced = await persistOffset(acknowledged, cursor: cursor) else {
                return .failed(error: "Telegram could not reconcile durable inbox offset")
            }
            offset = advanced
        }

        let pending = recoveredClaims.filter { $0.phase == .pending }.sorted { $0.updateId < $1.updateId }
        var persistedOffset = offset
        for claim in pending {
            if let outcome = await processUpdate(claim.update, updateInbox: updateInbox, cursor: cursor,
                                                 persistedOffset: &persistedOffset) { return outcome }
        }

        let firstPoll = await lastSuccessfulPollAt == nil
        var result: TelegramPollResult
        switch await pollForUpdates(offset: persistedOffset) {
        case .proceed(let polled): result = polled
        case .end(let outcome): return outcome
        }

        if result.updates.max(by: { $0.updateId < $1.updateId })?.message?.album != nil {
            switch await pollForUpdates(offset: persistedOffset, waitSeconds: 0) {
            case .end(let outcome): return outcome
            case .proceed(let whole): result = whole
            }
        }

        var updatesById: [Int: TelegramUpdate] = [:]
        for update in result.updates { updatesById[update.updateId] = update }
        for claim in pending { updatesById.removeValue(forKey: claim.updateId) }
        let updates = TelegramUpdate.together(updatesById.values.sorted { $0.updateId < $1.updateId })

        for candidateUpdate in updates {
            if let outcome = await processUpdate(candidateUpdate, updateInbox: updateInbox, cursor: cursor,
                                                 persistedOffset: &persistedOffset) { return outcome }
        }

        let finalOffset = max(persistedOffset, result.nextOffset)
        if finalOffset != persistedOffset {
            guard await persistOffset(finalOffset, cursor: cursor) != nil else {
                return .failed(error: "Telegram final poll offset could not be persisted")
            }
        }
        let worked = firstPoll || !pending.isEmpty || !updates.isEmpty || finalOffset != offset
        if worked { await updateInbox.pruneTerminalClaims(dataRoot: dataRoot) }
        await turnCardRestartRepairer.scheduleRepair(afterWork: worked) { await repairInterruptedTurnCardsIfNeeded() }
        return .completed(result: "Telegram poll processed \(pending.count + updates.count) update(s)")
    }

    private func reconcileRecoveredClaims(updateInbox: TelegramUpdateInbox) async -> TickStep<[TelegramUpdateClaim]> {
        let recoveredClaims: [TelegramUpdateClaim]
        do {
            let snapshots = try await updateInbox.recoverableClaims()
            var reconciled: [TelegramUpdateClaim] = []
            reconciled.reserveCapacity(snapshots.count)
            for claim in snapshots {
                do {
                    if claim.phase == .awaitingSpeechPermission {
                        if SpeechListener.isAllowed || !hearsVoice {
                            reconciled.append(try await updateInbox.transition(
                                updateId: claim.updateId, from: [.awaitingSpeechPermission], to: .pending
                            ))
                        } else {
                            reconciled.append(claim)
                        }
                        continue
                    }
                    if claim.phase == .processing,
                       await turnCoordinator.isUpdateProcessing(claim.updateId) {
                        reconciled.append(claim)
                    } else if claim.phase == .processing {
                        let quarantined = try await updateInbox.transition(
                            updateId: claim.updateId,
                            from: [.processing],
                            to: .outcomeUnknown
                        )
                        if try await !["completed", "failed_before_answer"].contains(recoverReply(quarantined)) {
                            await recordError(
                                context: "recover_update_outcome_unknown",
                                error: "update \(claim.updateId) was processing when the prior Telegram loop stopped; automatic replay was suppressed"
                            )
                        }
                        reconciled.append(quarantined)
                    } else if claim.phase == .outcomeUnknown {
                        _ = try await recoverReply(claim)
                    } else {
                        reconciled.append(claim)
                    }
                } catch is CancellationError { return .end(.skipped(reason: "Telegram poll cancelled")) }
                catch {
                    if let terminal = await quarantineRecovery(claim, error: error) { reconciled.append(terminal) }
                }
            }
            recoveredClaims = reconciled
        } catch is CancellationError { return .end(.skipped(reason: "Telegram poll cancelled")) }
        catch {
            let failure = updateInbox.repairFailure(error, dataRoot: dataRoot)
            await recordError(context: "update_inbox_load", error: failure.message)
            return .end(.failed(error: failure.message))
        }
        return .proceed(recoveredClaims)
    }

    private func pollForUpdates(offset: Int, waitSeconds: Int = 25) async -> TickStep<TelegramPollResult> {
        let result: TelegramPollResult
        guard await pollBackoff.shouldAttempt() else {
            return .end(.backingOff(reason: "Telegram poll backoff active"))
        }
        await syncCommandMenuIfNeeded()
        do {
            result = try await bot.longPoll(
                token: token, offset: offset,
                timeoutSeconds: waitSeconds, session: longPollSession
            )
        } catch is CancellationError {
            return .end(.skipped(reason: "Telegram poll cancelled"))
        } catch {
            let retryDelay = await pollBackoff.recordFailure(error)
            let failures = await pollBackoff.failureCount()
            FileHandle.standardError.write(Data(
                unsafe """
                    TelegramPollLoop: poll failed (failure #\(failures), next attempt in \(String(format: "%.1f", retryDelay))s): \
                    \(TurnSecretRedactor.redactText(String(describing: error)))\n
                    """.utf8
            ))
            await recordError(context: "poll", error: String(describing: error))
            await writeStatePatch([
                "pollBackoffFailures": .int(Int64(failures)),
                "pollBackoffRetryDelaySeconds": .double(retryDelay),
            ])
            return .end(.failed(error: TurnSecretRedactor.redactText("Telegram long poll: \(error)")))
        }
        let recovered = await pollBackoff.failureCount() > 0
        await pollBackoff.recordSuccess()
        if recovered { await approvalHandler?.startApprovalDelivery(reconnected: true) }
        let checkpointDue = await longPollSession.recordSuccessfulPoll()
        if checkpointDue || recovered || !result.updates.isEmpty {
            await writeStatePatch([
                "lastPollAt": .string(NativeTimestampFormat.fractionalZulu(Date())),
                "lastError": .null,
                "pollBackoffFailures": .int(0),
                "pollBackoffRetryDelaySeconds": .null,
            ])
        }
        return .proceed(result)
    }

    func retainForSpeechPermission(error: Error, card: TelegramTurnProgressCardDriver,
                                   update: TelegramUpdate, message: TelegramMessage, text: String) async {
        await settle {
            do {
                _ = try await TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot).transition(
                    updateId: update.updateId, from: [.processing], to: .awaitingSpeechPermission)
            } catch {
                await recordError(context: "speech_permission_settlement", error: String(describing: error),
                    update: update, message: message, text: text)
                return
            }
            await card.transition(.failed(reason: Self.chatErrorNotice(for: error)))
            await recordError(context: "media_preparation", error: String(describing: error), update: update, message: message, text: text)
            await onCapabilityDenied?("speechRecognition")
            if await !voicePermissionNotice.sent {
                do {
                    try await Self.defaultSendMessage(token, message.destination, """
                        The voice note is saved. I've asked the Mac for Speech Recognition: allow it there and I'll transcribe this note \
                        and the next ones by myself. If the Mac refused it before, the card in NativeAgent opens the exact pane.
                        """)
                    await voicePermissionNotice.setSent(true)
                } catch {
                    await recordError(context: "send_voice_permission_notice", error: String(describing: error),
                        update: update, message: message, text: nil)
                }
            }
        }
    }
}
