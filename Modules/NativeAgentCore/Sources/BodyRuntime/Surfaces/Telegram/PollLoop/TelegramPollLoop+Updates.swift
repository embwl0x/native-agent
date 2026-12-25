import SenseCore
import Foundation
import NativeAgentShared
import MacNerves
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import MindCore
// Blueprint: | `TelegramPollLoop+Updates.swift` | `TelegramPollLoop`: one claimed update's stages from durable claim to settlement: `processUpdate` (claim, offset, processing, completion), `routeUpdate` (card buttons, then the message), `readIncomingMessage` (sender, mention and attachment admission), `routeCommand`, `startChatTurn` (pinned session, Stop, and the tracked turn that holds its readings and its opening until it ends) |

extension TelegramPollLoop {
    enum TickStep<Value> {
        case proceed(Value)
        case end(LoopTickOutcome)
    }

    enum UpdateRouting {
        case complete, handled
        case end(LoopTickOutcome)
    }

    func processUpdate(_ candidateUpdate: TelegramUpdate, updateInbox: TelegramUpdateInbox, cursor: TelegramOffsetCursor,
                       persistedOffset: inout Int) async -> LoopTickOutcome? {
        let claim: TelegramUpdateClaim
        do {
            let belonging = try await updateInbox.belonging(candidateUpdate)
            guard case .arrival(let arriving) = belonging else {
                await recordSeen(update: candidateUpdate)
                if case .unheldEdit = belonging {
                    await recordBlocked(reason: "edit_of_unheld_message", update: candidateUpdate, message: candidateUpdate.message, text: nil)
                }
                return await keepOffset(of: candidateUpdate, cursor: cursor, persistedOffset: &persistedOffset)
            }
            guard let pending = try await updateInbox.ensurePending(arriving) else { return nil }
            claim = pending
        } catch {
            await recordError(context: "update_inbox_claim", error: String(describing: error), update: candidateUpdate)
            return .failed(error: "Telegram update \(candidateUpdate.updateId) could not be claimed durably")
        }
        let update = claim.update
        switch claim.phase {
        case .completed, .outcomeUnknown, .sentUnconfirmed, .failedBeforeAnswer, .quarantined, .stopped:
            return nil
        case .awaitingSpeechPermission:
            return nil
        case .processing:
            if await turnCoordinator.isUpdateProcessing(claim.updateId) {
                return nil
            }
            do {
                _ = try await updateInbox.transition(updateId: update.updateId, from: [.processing], to: .outcomeUnknown)
            } catch {
                await recordError(context: "update_inbox_unknown", error: String(describing: error), update: update)
                return .failed(error: "Telegram could not retain the uncertain update: \(error)")
            }
            return nil
        case .pending:
            await recordSeen(update: update)
            if let failure = await keepOffset(of: update, cursor: cursor, persistedOffset: &persistedOffset) { return failure }
            guard await turnCoordinator.admitPolledUpdate(update.updateId) else {
                return .skipped(reason: "Telegram update kept pending", healthNeutral: true)
            }
            do {
                let processing = try await updateInbox.transition(
                    updateId: update.updateId,
                    from: [.pending],
                    to: .processing
                )
                guard processing.phase == .processing else {
                    await turnCoordinator.endUpdateProcessing(update.updateId)
                    return .failed(error: "Telegram update \(update.updateId) could not enter processing")
                }
            } catch {
                await turnCoordinator.endUpdateProcessing(update.updateId)
                await recordError(context: "update_inbox_processing", error: String(describing: error), update: update)
                return .failed(error: "Telegram update \(update.updateId) could not enter processing")
            }
        }

        switch await routeUpdate(update, claim: claim, updateInbox: updateInbox) {
        case .complete: break
        case .handled: return nil
        case .end(let outcome): return outcome
        }
        let completion = await settleCompletedUpdate(update, updateInbox: updateInbox)
        switch completion {
        case .success(let completed):
            guard completed.phase == .completed else {
                return .failed(error: "Telegram update \(update.updateId) could not be settled")
            }
            return nil
        case .failure:
            return .failed(error: "Telegram update \(update.updateId) completed but its durable claim could not settle")
        }
    }

    private func keepOffset(of update: TelegramUpdate, cursor: TelegramOffsetCursor, persistedOffset: inout Int) async -> LoopTickOutcome? {
        guard let offset = update.nextOffset else { return .failed(error: "Telegram update ID has no representable successor") }
        guard offset > persistedOffset else { return nil }
        guard let advanced = await persistOffset(offset, cursor: cursor) else {
            return .failed(error: "Telegram update \(update.updateId) was claimed but its offset could not be persisted")
        }
        persistedOffset = advanced
        return nil
    }

    private func routeUpdate(_ update: TelegramUpdate, claim: TelegramUpdateClaim,
                             updateInbox: TelegramUpdateInbox) async -> UpdateRouting {
        if let callback = update.callbackQuery,
           await handleTurnControlCallback(update: update, callback: callback) {
            return .complete
        }
        if let callback = update.callbackQuery,
           await handleModelSelectionCallback(update: update, callback: callback) {
            return .complete
        }
        if let callback = update.callbackQuery, let parsed = TelegramApprovalCallback(callback) {
            await handleApprovalCallback(update: update, parsed: parsed, updateInbox: updateInbox)
            return .handled
        }
        if let id = update.callbackQuery?.objectValue?["id"]?.stringValue {
            await answerRecordedCallback(id, text: "This button no longer does anything; answer the card in the Inbox on the Mac or the phone.",
                context: "unread_callback_answer", update: update)
            return .complete
        }
        guard let msg = update.message else {
            await recordBlocked(reason: "no_message", update: update, message: nil, text: nil)
            return .complete
        }
        let admitted: TelegramSaying?
        do {
            admitted = try await readIncomingMessage(update: update, msg: msg)
        } catch {
            return await retainPendingBotIdentity(update: update, updateInbox: updateInbox)
        }
        guard let saying = admitted else { return .complete }
        let text = saying.label
        if let routed = await routeCommand(update: update, msg: msg, text: text, updateInbox: updateInbox) { return routed }
        guard attachmentChatHandler != nil else {
            await recordBlocked(reason: "chat_handler_not_configured", update: update, message: msg, text: text)
            return .complete
        }
        var handoffText = text
        if text.contains("@"), let username = await resolveBotUsername() {
            handoffText = text.split(whereSeparator: { $0.isWhitespace })
                .filter { String($0).compare("@\(username)", options: .caseInsensitive) != .orderedSame }
                .joined(separator: " ")
        }
        if UserMessageIntentSignals.isControlHandoff(handoffText) {
            await runCommandDetached(update: update, message: msg, text: handoffText, command: nil, updateInbox: updateInbox)
            return .handled
        }
        return await startChatTurn(update: update, claim: claim, msg: msg, saying: saying,
            text: text, handoffText: handoffText, updateInbox: updateInbox)
    }

    private struct BotIdentityUnavailable: Error {}

    private func readIncomingMessage(update: TelegramUpdate, msg: TelegramMessage) async throws(BotIdentityUnavailable)
        -> TelegramSaying? {
        let saying = await self.saying(msg)
        guard !saying.isEmpty else {
            await recordBlocked(reason: "empty_or_non_text", update: update, message: msg, text: msg.text)
            return nil
        }
        switch Self.inboundAuthorizationDecision(
            allowedChatIds: allowedChatIds,
            allowedUserIds: allowedUserIds,
            chatId: msg.chatId,
            fromUserId: msg.fromUserId
        ) {
        case .allowlistEmpty:
            FileHandle.standardError.write(Data("""
                TelegramPollLoop: dropping update \(update.updateId) — allowlist is EMPTY (fail-closed); add an approved \
                sender/group in Telegram settings\n
                """.utf8))
            await recordBlocked(reason: "allowlist_empty_fail_closed", update: update, message: msg, text: saying.own)
            return nil
        case .notAllowlisted:
            FileHandle.standardError.write(Data("""
                TelegramPollLoop: dropping update \(update.updateId) — chat_id \(msg.chatId) / from \(msg.fromUserId ?? 0) not \
                allowlisted\n
                """.utf8))
            await recordBlocked(reason: "not_allowlisted", update: update, message: msg, text: saying.own)
            return nil
        case .allowed:
            break
        }
        if requireMention, msg.chatId < 0, msg.isLate != true, saying.own?.hasPrefix("/") != true {
            let mentions = msg.all.filter(\.isOwn).flatMap { part in
                Self.mentionedUsernames(in: part.text ?? part.fields["caption"]?.stringValue ?? "",
                                        entities: part.fields[part.text == nil ? "caption_entities" : "entities"])
            }
            let botUsername = mentions.isEmpty ? nil : await resolveBotUsername()
            if !mentions.isEmpty, botUsername == nil { throw BotIdentityUnavailable() }
            guard let botUsername, mentions.contains(botUsername.lowercased()) else {
                await recordBlocked(reason: "mention_required", update: update, message: msg, text: saying.own)
                return nil
            }
        }
        return saying
    }

    private func routeCommand(update: TelegramUpdate, msg: TelegramMessage, text: String,
                              updateInbox: TelegramUpdateInbox) async -> UpdateRouting? {
        guard text.hasPrefix("/") else { return nil }
        let command = TelegramCommandRegistry.parse(text: text)
        if msg.chatId < 0 || command != nil {
            if let addressedBot = TelegramCommandRegistry.addressedBotUsername(text: text) {
                guard let ownUsername = await resolveBotUsername() else {
                    return await retainPendingBotIdentity(update: update, updateInbox: updateInbox)
                }
                if addressedBot.compare(ownUsername, options: .caseInsensitive) != .orderedSame {
                    await recordBlocked(
                        reason: "command_for_other_bot",
                        update: update,
                        message: msg,
                        text: text
                    )
                    return .complete
                }
            }
            await runCommandDetached(update: update, message: msg, text: text, command: command, updateInbox: updateInbox)
            return .handled
        }
        return nil
    }

    func releaseClaimToPending(_ update: TelegramUpdate, updateInbox: TelegramUpdateInbox, context: String) async -> Bool {
        await settle {
            do {
                let pending = try await updateInbox.transition(updateId: update.updateId, from: [.processing], to: .pending)
                await turnCoordinator.endUpdateProcessing(update.updateId)
                return pending.phase == .pending
            } catch {
                await turnCoordinator.endUpdateProcessing(update.updateId)
                await recordError(context: context, error: String(describing: error), update: update)
                return false
            }
        }
    }

    private func retainPendingBotIdentity(update: TelegramUpdate, updateInbox: TelegramUpdateInbox) async -> UpdateRouting {
        guard await releaseClaimToPending(update, updateInbox: updateInbox, context: "bot_identity_pending") else {
            return .end(.failed(error: "Telegram update \(update.updateId) could not be retained pending bot identity"))
        }
        return .handled
    }

    private func startChatTurn(update: TelegramUpdate, claim: TelegramUpdateClaim, msg: TelegramMessage, saying: TelegramSaying,
                               text: String, handoffText: String,
                               updateInbox: TelegramUpdateInbox) async -> UpdateRouting {
        let turnSessionId: String
        do {
            if let saved = claim.resolvedSessionId {
                turnSessionId = saved
            } else {
                turnSessionId = try await TelegramSessionStore(dataRoot: dataRoot)
                    .activeSessionId(destination: msg.destination)
            }
        } catch is CancellationError {
            guard await releaseClaimToPending(update, updateInbox: updateInbox, context: "update_inbox_shutdown_hold") else {
                return .end(.failed(error: "Telegram update \(update.updateId) could not be saved for replay"))
            }
            return .end(.skipped(reason: "Telegram poll cancelled"))
        } catch {
            await recordError(context: "turn_session", error: String(describing: error), update: update, message: msg, text: text)
            let notice = if case .anchorUnavailable(let detail)? = error as? TelegramSessionStoreError {
                TurnSecretRedactor.redactText(detail)
            } else {
                Self.chatErrorNotice(for: error)
            }
            do {
                try await Self.defaultSendMessage(token, msg.destination, notice)
                await recordReceipt(kind: "error_notice", update: update, message: msg, text: text, reply: notice)
            } catch {
                await recordError(context: "send_session_error_notice", error: String(describing: error), update: update, message: msg, text: text)
            }
            return .complete
        }
        let queuedTurnId = claim.assistantRunId.flatMap(UUID.init(uuidString:)) ?? UUID()
        let traceTurnId = TurnTraceContext.mintTurnId()
        let ingress = telegramTurn(message: msg, session: turnSessionId, run: queuedTurnId.uuidString, id: traceTurnId)
        let registered: Turn
        do { registered = try TurnAdmission.registerStop(ingress, sessionID: turnSessionId) }
        catch {
            await recordError(context: "turn_registration", error: error.localizedDescription, update: update, message: msg, text: text)
            guard await releaseClaimToPending(update, updateInbox: updateInbox, context: "turn_registration") else {
                return .end(.failed(error: "Telegram update \(update.updateId) could not be saved for replay"))
            }
            return .handled
        }
        let turn = registered.with(\.macContinuation, await MacWorkContinuation.admit(handoffText))
        let signalArrival: @Sendable (String, String, TelegramSaying) -> Void = { runId, text, saying in
            var arrived: [String: JSONValue] = ["text": .string(saying.isOthers ? saying.others : text), "chat_id": .int(Int64(msg.chatId)),
                "message_id": .int(Int64(msg.messageId)), "user_id": msg.fromUserId.map { .int(Int64($0)) } ?? .null,
                "session_id": .string(turnSessionId), "turn_id": .string(turn.id), "run_id": .string(runId)]
            if msg.fromUserId.map({ !allowedUserIds.contains(Int64($0)) }) ?? true {
                arrived["agent"] = .string("telegram:" + (msg.fromUserId.map(String.init) ?? "unknown"))
            } else if saying.isOthers {
                arrived["agent"] = .string("telegram:forwarded")
            }
            AbilityStore(dataRoot: dataRoot).signal("message.arrived:telegram", arrived)
        }
        let turnBody: @Sendable (UUID) async -> Void = { turnId in
            let things = self.things()
            let opening = await openings?.hold(saying.words, in: turnSessionId, surface: "telegram")
            await things.start(saying.things)
            await runTurn(turnId: turnId, turn: turn, update: update, message: msg,
                text: text, sessionId: turnSessionId) { card, claimed in
                do {
                    var seen = claimed
                    while true {
                        guard let message = seen.message else { return nil }
                        var current = saying
                        if message != msg {
                            current = await self.saying(message)
                            await things.start(current.things)
                        }
                        let prepared = try await prepare(current, things: things, chatId: message.chatId, updateId: seen.updateId, turn: turn)
                        let standing = try await updateInbox.begin(seen)
                        guard standing == seen else { seen = standing; continue }
                        await openings?.end(in: turnSessionId)
                        signalArrival(turnId.uuidString, prepared.text, prepared.saying)
                        return (prepared.text, prepared.attachments, "reply",
                            TelegramChatAttemptContext(turn: turn, inHand: prepared.saying.inHand,
                                fromUserId: msg.fromUserId, threadId: msg.destination.threadId))
                    }
                } catch {
                    if Self.isSpeechPermissionDenial(error) {
                        await retainForSpeechPermission(error: error, card: card, update: update, message: msg, text: text)
                        return nil
                    }
                    guard Task.isCancelled || error is CancellationError,
                          await turnCoordinator.shutdownInterruptedTurn(turn: turn) else { throw error }
                    await settle {
                        await card.transition(.canceled(reason: "Interrupted by shutdown; message saved for retry"))
                        do {
                            _ = try await updateInbox.transition(updateId: update.updateId, from: [.processing],
                                to: .pending, resolvedSessionId: turnSessionId)
                        } catch {
                            await recordError(context: "media_preparation_settlement", error: String(describing: error),
                                update: update, message: msg, text: text)
                        }
                    }
                    return nil
                }
            }
            await settle {
                await things.cancel()
                if let opening { await openings?.end(opening, in: turnSessionId) }
            }
        }
        let turnOperation: @Sendable (UUID) async -> Void = { turnId in
            await TurnTraceContext.$turnId.withValue(turn.id) {
                await turnBody(turnId)
            }
        }
        guard await turnCoordinator.startTrackedTurn(id: queuedTurnId, destination: msg.destination, text: text,
            priority: .userInitiated, turn: turn, operation: turnOperation) else {
            TurnAdmission.releaseStop(turn)
            guard await releaseClaimToPending(update, updateInbox: updateInbox, context: "update_inbox_shutdown_hold") else {
                return .end(.failed(error: "Telegram update \(update.updateId) could not be saved for replay"))
            }
            return .handled
        }
        return .handled
    }
}
