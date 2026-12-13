import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Retry.swift` | Telegram retry continues proven-interrupted work, resends a kept answer or repeats finished work, bound to the conversation, message and requester |

extension TelegramPollLoop {
    private enum RetryState: Equatable { case active, waitingSpeech, owned, kept, finished, interrupted }

    func handleRetryCommand(
        args: [String],
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        admissionReady: @Sendable () -> Void
    ) async -> Bool {
        defer { admissionReady() }
        func say(_ words: String, kind: String = "retry_unavailable") async -> Bool {
            admissionReady()
            await sendCommandReply(words, kind: kind, update: update, message: message, text: text)
            return false
        }
        let unreadable = "I couldn't read the saved answer delivery. Check the Mac error log before retrying."
        let updateInbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        let claims: [TelegramUpdateClaim]
        let retryClaim: TelegramUpdateClaim
        let bound: String
        do {
            retryClaim = try updateInbox.claim(updateId: update.updateId)
            guard let session = try await TelegramSessionStore(dataRoot: dataRoot).boundSessionId(destination: message.destination) else {
                return await say("There's no message to retry in this conversation.")
            }
            bound = session
            let lookup = try await updateInbox.claims(conversation: bound, chat: message.chatId)
            guard lookup.complete else { throw TelegramBotError.underlying(TelegramUpdateInbox.incompleteLookup) }
            claims = lookup.claims
        } catch {
            await recordError(context: "retry_input_read", error: String(describing: error), update: update)
            return await say(unreadable)
        }
        let replied = message.replyTo?.messageId
        let scoped = claims.filter { claim in
            guard claim.updateId != update.updateId, let source = claim.update.message,
                  Self.retryBelongs(claim, source: source, to: message, session: bound) else { return false }
            return replied.map { id in source.messageId == id || claim.resolvedRetryMessage?.messageId == id
                || claim.assistantDelivery?.confirmedMessageIds.contains(id) == true } ?? true
        }
        if args == ["resend"] {
            var waiting: [TelegramUpdateClaim] = []
            do {
                for claim in scoped where !Self.retryRestored(claim) {
                    if await turnCoordinator.isUpdateProcessing(claim.updateId) {
                        if claim.assistantDelivery?.isDelivered == false { return await say("I'm still delivering that answer.", kind: "retry_busy") }
                    } else if try await keptAnswer(claim) {
                        waiting.append(claim)
                    }
                }
            } catch {
                await recordError(context: "retry_saved_reply", error: String(describing: error), update: update)
                return await say(unreadable)
            }
            guard waiting.count == 1, let saved = waiting.first else {
                guard !waiting.isEmpty else { return await say("There's no saved answer waiting to be delivered in this conversation.") }
                return await say("\(waiting.count) saved answers are waiting here. Reply to the message you mean with /retry resend:\n"
                    + Self.retryChoices(waiting))
            }
            await resendSavedAnswer(saved, bound: bound, update: update, message: message, text: text,
                updateInbox: updateInbox, admissionReady: admissionReady)
            return false
        }
        guard attachmentChatHandler != nil else {
            return await say("I can't run anything here right now — chat isn't wired up on this surface.")
        }
        var latest: [Int: TelegramUpdateClaim] = [:]
        for claim in scoped where claim.updateId >= 0 {
            guard let source = Self.retryOrigin(claim) else { continue }
            if latest[source.messageId].map({ $0.updateId < claim.updateId }) ?? true { latest[source.messageId] = claim }
        }
        let groups = latest.values.filter { !Self.retryRestored($0) }.sorted { $0.updateId < $1.updateId }
        let again = args == ["again"]
        let target: TelegramUpdateClaim?
        let state: RetryState
        do {
            if retryClaim.resolvedRetryText != nil {
                guard let pinned = retryClaim.resolvedRetryMessage, retryClaim.resolvedRetrySourceSessionId.map({ $0 == bound }) ?? true,
                      retryClaim.resolvedSessionId.map({ $0 == bound }) ?? true else {
                    return await say("I couldn't verify which conversation that saved retry belongs to.")
                }
                target = groups.first { Self.retryOrigin($0)?.messageId == pinned.messageId }
            } else if replied != nil || again {
                target = groups.last
            } else {
                var interrupted: [TelegramUpdateClaim] = []
                for claim in groups where [.outcomeUnknown, .stopped, .failedBeforeAnswer].contains(claim.phase) {
                    if try await retryState(claim) == .interrupted { interrupted.append(claim) }
                }
                guard interrupted.count < 2 else {
                    return await say("\(interrupted.count) of your messages here stopped before an answer. Reply to the one you mean with /retry:\n"
                        + Self.retryChoices(interrupted))
                }
                target = interrupted.first ?? groups.last
            }
            guard let target else {
                return await say(replied == nil ? "There's no message of yours to retry in this conversation."
                    : "I can't find that message in this conversation; reply to one of your own messages with /retry.")
            }
            state = try await retryState(target)
        } catch {
            await recordError(context: "retry_saved_reply", error: String(describing: error), update: update)
            return await say(unreadable)
        }
        guard let target, let retryMessage = Self.retryOrigin(target) else { return false }
        switch state {
        case .interrupted: break
        case .active: return await say("I'm still working on that message.", kind: "retry_busy")
        case .waitingSpeech: return await say("That voice message is waiting for speech permission on the Mac; it continues once that is allowed.")
        case .owned: return await say("That message's work resumes on its own; it doesn't need /retry.")
        case .kept where !again: return await say("That answer is saved; /retry resend delivers it.")
        case .finished where !again: return await say("That message was already answered; /retry again repeats it.")
        case .kept, .finished: break
        }
        let sessionId = bound
        let retryText = retryClaim.resolvedRetryText ?? target.resolvedRetryText
            ?? retryMessage.text ?? Self.caption(from: retryMessage) ?? ""
        do {
            _ = try await updateInbox.transition(updateId: update.updateId, from: [.processing], to: .processing,
                resolvedRetryText: retryText, resolvedRetryMessage: retryMessage,
                resolvedRetrySourceSessionId: sessionId, resolvedSessionId: sessionId)
        } catch {
            await recordError(context: "retry_input", error: String(describing: error), update: update)
            return false
        }
        let id = UUID()
        let turn: Turn
        do {
            turn = try TurnAdmission.registerStop(telegramTurn(message: message, session: sessionId, run: id.uuidString), sessionID: sessionId)
        } catch {
            await recordError(context: "retry_registration", error: error.localizedDescription, update: update, message: message, text: text)
            return false
        }
        let cardAction = again ? "Repeating that message" : "Taking another run at that message"
        let retryOperation: @Sendable (UUID) async -> Void = { turnId in
            await runTurn(turnId: turnId, turn: turn, update: update, message: message,
                text: text, sessionId: sessionId) { card in
                await card.transition(.retrying(action: cardAction))
                let prepared: (text: String, attachments: [TelegramMediaAttachment], receiptKind: String)
                do {
                    prepared = try await prepareIncomingMedia(text: retryText,
                        caption: retryMessage.text ?? Self.caption(from: retryMessage),
                        voice: Self.voiceAttachment(from: retryMessage), media: Self.chatAttachment(from: retryMessage),
                        update: update, message: retryMessage, turn: turn)
                } catch {
                    guard !Task.isCancelled, Self.isSpeechPermissionDenial(error) else { throw error }
                    await retainForSpeechPermission(error: error, card: card, update: update, message: message, text: retryText)
                    return nil
                }
                return (prepared.text, prepared.attachments, "retry_reply",
                    TelegramChatAttemptContext(turn: turn, replyTo: retryMessage.replyTo,
                        fromUserId: retryMessage.fromUserId ?? message.fromUserId,
                        suppressUserAppend: true, threadId: message.destination.threadId))
            }
        }

        let started = await turnCoordinator.startTrackedTurn(id: id, destination: message.destination, text: retryText,
            turn: turn, operation: retryOperation)
        if !started { TurnAdmission.releaseStop(turn) }
        return started
    }

    private func retryState(_ claim: TelegramUpdateClaim) async throws -> RetryState {
        if await turnCoordinator.isUpdateProcessing(claim.updateId) || claim.phase == .pending || claim.phase == .processing { return .active }
        if claim.phase == .awaitingSpeechPermission { return .waitingSpeech }
        if try await keptAnswer(claim) { return .kept }
        if claim.noRecoverableAnswer || claim.phase == .completed && !claim.failedBeforeAnswer { return .finished }
        if let session = claim.assistantSessionId, let run = claim.assistantRunId {
            if ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).contains(where: { $0.sessionId == session && $0.runId == run }) { return .active }
            if try TurnRunner.hasResumableReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run) { return .owned }
        }
        return [.outcomeUnknown, .stopped, .failedBeforeAnswer].contains(claim.phase) ? .interrupted : .finished
    }

    private func keptAnswer(_ claim: TelegramUpdateClaim) async throws -> Bool {
        guard !claim.noRecoverableAnswer, !claim.isSettled else { return false }
        if let delivery = claim.assistantDelivery { return !delivery.isDelivered }
        guard let session = claim.assistantSessionId, let run = claim.assistantRunId,
              try TurnRunner.silentTurn(dataRoot: dataRoot, sessionId: session, runId: run) == nil,
              let response = try await TurnRunner.savedReply(dataRoot: dataRoot, sessionId: session, runId: run) else { return false }
        return !response.isSilentCompletion
    }

    private func resendSavedAnswer(_ saved: TelegramUpdateClaim, bound: String, update: TelegramUpdate, message: TelegramMessage,
                                   text: String, updateInbox: TelegramUpdateInbox, admissionReady: @Sendable () -> Void) async {
        admissionReady()
        do {
            try await updateInbox.withAssistantDeliveryLock(updateId: saved.updateId) {
                let claim = try updateInbox.claim(updateId: saved.updateId)
                guard let originalMessage = claim.update.message else {
                    throw TelegramUpdateInboxError.malformedClaim("\(claim.updateId).json")
                }
                let current = try await TelegramSessionStore(dataRoot: dataRoot).boundSessionId(destination: message.destination)
                guard claim.assistantRunId == saved.assistantRunId, claim.assistantSessionId == saved.assistantSessionId,
                      current == bound, !claim.noRecoverableAnswer, !Self.retryRestored(claim),
                      Self.retryBelongs(claim, source: originalMessage, to: message, session: bound) else {
                    await sendCommandReply("That saved answer changed while I looked; send /retry resend again.",
                        kind: "retry_unavailable", update: update, message: message, text: text)
                    return
                }
                guard let retained = try await retainedAssistantDelivery(for: claim), !retained.isDelivered else { return }
                let delivery = makeAssistantDelivery(
                    destination: message.destination, draftKey: "telegram:update:\(claim.updateId)", turn: nil, errorContext: "retry_saved_reply",
                    update: claim.update, message: originalMessage, text: nil, silent: retained.silent == true
                )
                switch await delivery.finalize(reply: retained.reply, savedDelivery: retained, resendUnknown: true) {
                case .held: break
                case .delivered:
                    _ = try await updateInbox.transition(updateId: claim.updateId,
                        from: [.processing, .completed, .outcomeUnknown, .sentUnconfirmed],
                        to: claim.failedBeforeAnswer ? .failedBeforeAnswer : .completed)
                    await recordReceipt(kind: "retry_reply", update: claim.update, message: originalMessage, text: text, reply: retained.reply)
                    await settleReplyCheckpoint(sessionId: claim.assistantSessionId, runId: claim.assistantRunId,
                        verdict: claim.failedBeforeAnswer ? "failed_before_answer" : "completed", update: claim.update)
                    await updateInbox.pruneTerminalClaims(dataRoot: dataRoot)
                case .failed(let reason), .outcomeUnknown(let reason):
                    await sendCommandReply(reason, kind: "retry_delivery_pending", update: update, message: message, text: text)
                }
            }
        } catch {
            await recordError(context: "retry_saved_reply", error: String(describing: error), update: update)
            await sendCommandReply("I couldn't read the saved answer delivery. Check the Mac error log before retrying.",
                kind: "retry_unavailable", update: update, message: message, text: text)
        }
    }

    private static func retryBelongs(_ claim: TelegramUpdateClaim, source: TelegramMessage, to message: TelegramMessage,
                                     session: String) -> Bool {
        source.destination == message.destination && (message.chatId > 0 || source.fromUserId == message.fromUserId)
            && (claim.assistantSessionId ?? claim.resolvedSessionId) == session
    }

    private static func retryRestored(_ claim: TelegramUpdateClaim) -> Bool {
        claim.phase == .quarantined || claim.phase == .stopped && claim.quarantineReason == DataRootLife.stoppedReason
    }

    private static func retryOrigin(_ claim: TelegramUpdateClaim) -> TelegramMessage? {
        claim.resolvedRetryText != nil ? claim.resolvedRetryMessage : claim.update.message
    }

    private static func retryChoices(_ claims: [TelegramUpdateClaim]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, HH:mm"
        return claims.prefix(8).map { claim in
            guard claim.updateId >= 0, let source = retryOrigin(claim) else { return "• an answer I started on my own" }
            let media = chatAttachment(from: source)
            let kind = voiceAttachment(from: source) != nil ? "voice" : media?.kind == "photo" ? "photo" : media != nil ? "file" : "text"
            return "• " + formatter.string(from: Date(timeIntervalSince1970: TimeInterval(source.date))) + " · " + kind
        }.joined(separator: "\n")
    }
}
