import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Retry.swift` | Telegram retry continues proven-interrupted work, resends a kept answer or repeats finished work, bound to the conversation, message and requester |

extension TelegramPollLoop {
    private enum RetryState: Equatable { case active, waitingSpeech, owned, kept, finished, interrupted }

    private enum RetryChoice {
        case run(TelegramMessage)
        case resend(TelegramUpdateClaim)
        case notice(String, kind: String = "retry_unavailable")
    }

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
        do {
            switch try await retryChoice(args, claims: claims, retryClaim: retryClaim, message: message, bound: bound) {
            case .notice(let words, let kind): return await say(words, kind: kind)
            case .resend(let saved):
                await resendSavedAnswer(saved, bound: bound, update: update, message: message, text: text,
                    updateInbox: updateInbox, admissionReady: admissionReady)
                return false
            case .run(let source):
                return await runRetry(source, sessionId: bound, again: args == ["again"], update: update,
                    message: message, text: text, updateInbox: updateInbox)
            }
        } catch {
            await recordError(context: "retry_saved_reply", error: String(describing: error), update: update)
            return await say(unreadable)
        }
    }

    private func retryChoice(_ args: [String], claims: [TelegramUpdateClaim], retryClaim: TelegramUpdateClaim,
                             message: TelegramMessage, bound: String) async throws -> RetryChoice {
        let replied = message.replyTo?.messageId
        let scoped = claims.filter { claim in
            guard claim.updateId != retryClaim.updateId, let source = claim.update.message,
                  Self.retryBelongs(claim, source: source, to: message, session: bound) else { return false }
            guard let replied else { return true }
            let delivery = claim.assistantDelivery
            return (source.all + (claim.resolvedRetryMessage?.all ?? [])).contains { $0.messageId == replied }
                || delivery?.previewMessageIds?.contains(replied) == true || delivery?.confirmedMessageIds.contains(replied) == true || delivery?.fileMessageIds?.contains(replied) == true
        }
        if args == ["resend"] {
            var waiting: [TelegramUpdateClaim] = []
            var preview = false
            for claim in scoped where !Self.retryRestored(claim) {
                if await turnCoordinator.isUpdateProcessing(claim.updateId) {
                    if claim.assistantDelivery?.isDelivered == false {
                        return .notice("I'm still delivering that answer.", kind: "retry_busy")
                    }
                } else if try await keptAnswer(claim) {
                    waiting.append(claim)
                } else if claim.assistantDelivery?.isPreview == true, try await retryState(claim) == .interrupted {
                    preview = true
                }
            }
            if waiting.isEmpty, preview {
                return .notice("Only a preview was saved. It may have appeared in the chat. Use /retry to run the message again.")
            }
            guard waiting.count == 1, let saved = waiting.first else {
                guard !waiting.isEmpty else { return .notice("There's no saved answer waiting to be delivered in this conversation.") }
                return .notice("\(waiting.count) saved answers are waiting here. Reply to the message you mean with /retry resend:\n"
                    + Self.retryChoices(waiting))
            }
            return .resend(saved)
        }
        guard attachmentChatHandler != nil else {
            return .notice("I can't run anything here right now — chat isn't wired up on this surface.")
        }
        var latest: [Int: TelegramUpdateClaim] = [:]
        for claim in scoped where claim.updateId >= 0 {
            guard let source = Self.retryOrigin(claim) else { continue }
            if latest[source.messageId].map({ $0.updateId < claim.updateId }) ?? true { latest[source.messageId] = claim }
        }
        let groups = latest.values.filter { !Self.retryRestored($0) }.sorted { $0.updateId < $1.updateId }
        let again = args == ["again"]
        let target: TelegramUpdateClaim?
        if retryClaim.resolvedRetryText != nil {
            guard let pinned = retryClaim.resolvedRetryMessage, retryClaim.resolvedRetrySourceSessionId.map({ $0 == bound }) ?? true,
                  retryClaim.resolvedSessionId.map({ $0 == bound }) ?? true else {
                return .notice("I couldn't verify which conversation that saved retry belongs to.")
            }
            target = groups.first { Self.retryOrigin($0)?.messageId == pinned.messageId }
        } else if replied != nil || again {
            target = groups.last
        } else {
            var interrupted: [TelegramUpdateClaim] = []
            for claim in groups where claim.assistantDelivery?.isPreview == true || [.outcomeUnknown, .stopped, .failedBeforeAnswer].contains(claim.phase) {
                if try await retryState(claim) == .interrupted { interrupted.append(claim) }
            }
            guard interrupted.count < 2 else {
                return .notice("\(interrupted.count) of your messages here stopped before an answer. Reply to the one you mean with /retry:\n"
                    + Self.retryChoices(interrupted))
            }
            target = interrupted.first ?? groups.last
        }
        guard let target else {
            return .notice(replied == nil ? "There's no message of yours to retry in this conversation."
                : "I can't find that message in this conversation; reply to one of your own messages with /retry.")
        }
        let state = try await retryState(target)
        guard let retryMessage = Self.retryOrigin(target) else { return .notice("There's no message to retry in this conversation.") }
        switch state {
        case .interrupted: break
        case .active: return .notice("I'm still working on that message.", kind: "retry_busy")
        case .waitingSpeech: return .notice("That voice message is waiting for speech permission on the Mac; it continues once that is allowed.")
        case .owned: return .notice("That message's work resumes on its own; it doesn't need /retry.")
        case .kept where !again: return .notice("That answer is saved; /retry resend delivers it.")
        case .finished where !again: return .notice("That message was already answered; /retry again repeats it.")
        case .kept, .finished: break
        }
        return .run(retryMessage)
    }

    private func runRetry(_ retryMessage: TelegramMessage, sessionId: String, again: Bool, update: TelegramUpdate,
                          message: TelegramMessage, text: String, updateInbox: TelegramUpdateInbox) async -> Bool {
        let saying = await self.saying(retryMessage)
        let retryText = saying.label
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
            turn = try TurnAdmission.registerStop(telegramTurn(message: message, session: sessionId, run: id.uuidString,
                reading: retryMessage), sessionID: sessionId)
        } catch {
            await recordError(context: "retry_registration", error: error.localizedDescription, update: update, message: message, text: text)
            return false
        }
        let cardAction = again ? "Repeating that message" : "Taking another run at that message"
        let retryOperation: @Sendable (UUID) async -> Void = { turnId in
            let things = self.things()
            await things.start(saying.things)
            await runTurn(turnId: turnId, turn: turn, update: update, message: message,
                text: text, sessionId: sessionId) { card, _ in
                await card.transition(.retrying(action: cardAction))
                let prepared: PreparedSaying
                do { prepared = try await prepare(saying, things: things, chatId: retryMessage.chatId, updateId: update.updateId, turn: turn) }
                catch {
                    guard !Task.isCancelled, Self.isSpeechPermissionDenial(error) else { throw error }
                    await retainForSpeechPermission(error: error, card: card, update: update, message: message, text: retryText)
                    return nil
                }
                return (prepared.text, prepared.attachments, "retry_reply",
                    TelegramChatAttemptContext(turn: turn, inHand: prepared.saying.inHand,
                        fromUserId: retryMessage.fromUserId ?? message.fromUserId,
                        suppressUserAppend: true, threadId: message.destination.threadId))
            }
            await settle { await things.cancel() }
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
            if claim.assistantDelivery?.isPreview == true {
                if try TurnRunner.silentTurn(dataRoot: dataRoot, sessionId: session, runId: run) != nil { return .finished }
                if try TurnRunner.hasReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run) { return .owned }
            } else if try TurnRunner.hasResumableReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: run) { return .owned }
        }
        if claim.assistantDelivery?.isPreview == true { return .interrupted }
        return [.outcomeUnknown, .stopped, .failedBeforeAnswer].contains(claim.phase) ? .interrupted : .finished
    }

    private func keptAnswer(_ claim: TelegramUpdateClaim) async throws -> Bool {
        guard !claim.noRecoverableAnswer, !claim.isSettled else { return false }
        if let run = claim.assistantRunId, claim.settledAssistantRuns[run] == "completed" { return false }
        if let delivery = claim.assistantDelivery, !delivery.isPreview { return delivery.canResend }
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
                guard let retained = try await retainedAssistantDelivery(for: claim), retained.canResend else {
                    await sendCommandReply("There's no saved answer waiting to be delivered in this conversation.",
                        kind: "retry_unavailable", update: update, message: message, text: text)
                    return
                }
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

    static func retryOrigin(_ claim: TelegramUpdateClaim) -> TelegramMessage? {
        claim.resolvedRetryText != nil ? claim.resolvedRetryMessage : claim.update.message
    }

    private static func retryChoices(_ claims: [TelegramUpdateClaim]) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, HH:mm"
        return claims.prefix(8).map { claim in
            guard claim.updateId >= 0, let source = retryOrigin(claim) else { return "• an answer I started on my own" }
            let kinds = source.all.flatMap { TelegramContent($0.fields, anyKind: true).things.map(\.kind) }
            let kind = kinds.contains("voice") ? "voice" : kinds.contains("photo") ? "photo" : kinds.isEmpty ? "text" : "file"
            return "• " + formatter.string(from: Date(timeIntervalSince1970: TimeInterval(source.date))) + " · " + kind
        }.joined(separator: "\n")
    }
}
