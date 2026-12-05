import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Retry.swift` | Explicit Telegram retry of retained delivery and exact saved answers. |

extension TelegramPollLoop {
    func handleRetryCommand(
        args: [String],
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        admissionReady: @Sendable () -> Void
    ) async -> Bool {
        defer { admissionReady() }
        let updateInbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        let claims: [TelegramUpdateClaim]
        do {
            claims = try await updateInbox.snapshots()
            var pending: TelegramUpdateClaim?
            for claim in claims.reversed()
                where claim.update.message?.destination == message.destination {
                if await turnCoordinator.isUpdateProcessing(claim.updateId) {
                    if claim.assistantDelivery?.isDelivered == false {
                        pending = claim
                        break
                    }
                    continue
                }
                if try await retainedAssistantDelivery(for: claim)?.isDelivered == false {
                    pending = claim
                    break
                }
            }
            if let saved = pending {
                admissionReady()
                if await turnCoordinator.isUpdateProcessing(saved.updateId) {
                    await sendCommandReply("I'm still delivering that answer.", kind: "retry_busy", update: update, message: message, text: text)
                } else {
                    try await updateInbox.withAssistantDeliveryLock(updateId: saved.updateId) {
                        let claim = try updateInbox.claim(updateId: saved.updateId)
                        guard let originalMessage = claim.update.message else {
                            throw TelegramUpdateInboxError.malformedClaim("\(claim.updateId).json")
                        }
                        guard let retained = try await retainedAssistantDelivery(for: claim), !retained.isDelivered else { return }
                        let delivery = makeAssistantDelivery(
                            destination: message.destination, draftKey: "telegram:update:\(claim.updateId)", turn: nil, errorContext: "retry_saved_reply",
                            update: claim.update, message: originalMessage, text: nil, silent: retained.silent == true
                        )
                        switch await delivery.finalize(reply: retained.reply, savedDelivery: retained, resendUnknown: args == ["resend"]) {
                        case .held: break
                        case .delivered:
                            let verdict = claim.failedBeforeAnswer ? "failed_before_answer" : "completed"
                            if let session = claim.assistantSessionId, let run = claim.assistantRunId {
                                try await settleReplyCheckpoint(sessionId: session, runId: run, verdict: verdict)
                            }
                            _ = try await updateInbox.transition(updateId: claim.updateId,
                                from: [.processing, .completed, .outcomeUnknown, .sentUnconfirmed],
                                to: claim.failedBeforeAnswer ? .failedBeforeAnswer : .completed)
                            await updateInbox.pruneTerminalClaims(dataRoot: dataRoot)
                            await recordReceipt(kind: "retry_reply", update: claim.update, message: originalMessage, text: text, reply: retained.reply)
                        case .failed(let reason), .outcomeUnknown(let reason):
                            await sendCommandReply(reason, kind: "retry_delivery_pending", update: update, message: message, text: text)
                        }
                    }
                }
                return false
            }
        } catch {
            admissionReady()
            await recordError(context: "retry_saved_reply", error: String(describing: error), update: update)
            await sendCommandReply("I couldn't read the saved answer delivery. Check the Mac error log before retrying.",
                kind: "retry_unavailable", update: update, message: message, text: text)
            return false
        }
        if args == ["resend"] {
            admissionReady()
            await sendCommandReply("There's no saved answer waiting to be delivered.", kind: "retry_unavailable", update: update, message: message, text: text)
            return false
        }
        guard attachmentChatHandler != nil else {
            admissionReady()
            await sendCommandReply(
                "I can't run anything here right now — chat isn't wired up on this surface.",
                kind: "retry_unavailable",
                update: update,
                message: message,
                text: text
            )
            return false
        }
        // Queued retries retain their resolved request across restart.
        let retryClaim: TelegramUpdateClaim
        let boundSessionId: String?
        do {
            retryClaim = try updateInbox.claim(updateId: update.updateId)
            boundSessionId = try await TelegramSessionStore(dataRoot: dataRoot).boundSessionId(destination: message.destination)
        } catch {
            await recordError(context: "retry_input_read", error: String(describing: error), update: update)
            return false
        }
        let input: (text: String, message: TelegramMessage?, sessionId: String?)?
        if let pinned = retryClaim.resolvedRetryText {
            var sourceSessionId = retryClaim.resolvedRetrySourceSessionId
            if sourceSessionId == nil, let original = retryClaim.resolvedRetryMessage,
               original.destination == message.destination {
                let sessions = Set(claims.compactMap { claim -> String? in
                    guard claim.updateId >= 0, claim.updateId != retryClaim.updateId,
                          claim.phase != .quarantined, let source = claim.update.message,
                          source.destination == original.destination, source.messageId == original.messageId,
                          source.fromUserId == original.fromUserId else { return nil }
                    return claim.resolvedSessionId ?? claim.assistantSessionId
                })
                if sessions.count == 1 { sourceSessionId = sessions.first }
            }
            input = (pinned, retryClaim.resolvedRetryMessage, sourceSessionId)
        } else {
            input = await turnCoordinator.lastUserMessage(destination: message.destination).map {
                ($0.text, $0.message, $0.sessionId)
            }
        }
        guard let input, let sessionId = input.sessionId, sessionId == boundSessionId,
              retryClaim.resolvedSessionId == nil || retryClaim.resolvedSessionId == sessionId else {
            admissionReady()
            await sendCommandReply(
                retryClaim.resolvedRetryText != nil && input?.sessionId == nil
                    ? "I couldn't verify which conversation that saved retry belongs to."
                    : "There's no message to retry in this conversation.",
                kind: "retry_unavailable",
                update: update,
                message: message,
                text: text
            )
            return false
        }
        let (retryText, retryMessage, _) = input
        do {
            _ = try await updateInbox.transition(updateId: update.updateId, from: [.processing], to: .processing,
                resolvedRetryText: retryText, resolvedRetryMessage: retryMessage,
                resolvedRetrySourceSessionId: sessionId, resolvedSessionId: sessionId)
        } catch {
            await recordError(context: "retry_input", error: String(describing: error), update: update)
            return false
        }
        let retryOperation: @Sendable (UUID) async -> Void = { turnId in
            let turn = telegramTurn(message: message, session: sessionId, run: turnId.uuidString)
            await runTurn(turnId: turnId, turn: turn, update: update, message: message,
                text: text, sessionId: sessionId) { card in
                await card.transition(.retrying(action: "Taking another run at your last message"))
                let prepared: (text: String, attachments: [TelegramMediaAttachment], receiptKind: String)
                if let retryMessage {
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
                } else { prepared = (retryText, [], "reply") }
                return (prepared.text, prepared.attachments, "retry_reply",
                    TelegramChatAttemptContext(turn: turn, replyTo: retryMessage?.replyTo,
                        fromUserId: retryMessage?.fromUserId ?? message.fromUserId,
                        suppressUserAppend: true, threadId: message.destination.threadId))
            }
        }

        return await turnCoordinator.startTrackedTurn(destination: message.destination, text: retryText,
            operation: retryOperation)
    }

}
