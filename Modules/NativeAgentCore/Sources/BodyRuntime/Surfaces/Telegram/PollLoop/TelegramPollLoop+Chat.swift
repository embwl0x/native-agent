import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Chat.swift` | Telegram chat turn execution, evidence and terminal outcome. |

extension TelegramPollLoop {
    func runTurn(
        turnId: UUID,
        turn: Turn,
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        sessionId: String,
        prepare: @Sendable (TelegramTurnProgressCardDriver) async throws -> (
            text: String, attachments: [TelegramMediaAttachment], receiptKind: String,
            context: TelegramChatAttemptContext)?
    ) async -> String? {
        let inbox = TelegramUpdateInbox(offsetURL: offsetURL, dataRoot: dataRoot)
        await turnCoordinator.beginUpdateProcessing(update.updateId)
        do {
            let processing = try await inbox.transition(
                updateId: update.updateId, from: [.processing], to: .processing,
                assistantRunId: turnId.uuidString, assistantSessionId: sessionId, resolvedSessionId: sessionId)
            guard processing.phase == .processing else {
                await turnCoordinator.endUpdateProcessing(update.updateId)
                return nil
            }
        } catch {
            await turnCoordinator.endUpdateProcessing(update.updateId)
            await recordError(context: "queued_update_start", error: String(describing: error),
                update: update, message: message, text: text)
            return nil
        }
        let card = await makeTurnProgressCard(destination: message.destination, turnId: turnId,
            errorContext: "turn_card", update: update, message: message, text: text)
        guard await turnCoordinator.attachCard(card, destination: message.destination, turnId: turnId) else {
            do { _ = try await inbox.transition(updateId: update.updateId, from: [.processing], to: .outcomeUnknown) }
            catch { await recordError(context: "turn_card_claim", error: String(describing: error), update: update, message: message) }
            await turnCoordinator.endUpdateProcessing(update.updateId)
            return nil
        }
        await card.start()
        let delivery = makeAssistantDelivery(destination: message.destination, draftKey: turn.id, turn: turn,
            errorContext: "send_reply", update: update, message: message, text: text)
        var preparedText: String?
        var readBy: String?
        var silent = false
        var interrupted = false
        do {
            if ChatCancelFlag.isRaised(ChatCancelFlag.stop(on: turn)) { throw CancellationError() }
            guard let prepared = try await prepare(card) else {
                await turnCoordinator.endUpdateProcessing(update.updateId)
                return nil
            }
            preparedText = prepared.text
            await card.transition(.working(action: nil))
            try Task.checkCancellation()
            let (reply, imagePaths, readingTurn) = try await runChatHandler(
                destination: message.destination, text: prepared.text, attachments: prepared.attachments,
                progress: makeProgressSink(delivery: delivery, card: card), context: prepared.context)
            readBy = readingTurn
            if readingTurn == nil, reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, imagePaths.isEmpty {
                silent = try TurnRunner.silentTurn(
                    dataRoot: dataRoot, sessionId: sessionId, runId: turnId.uuidString) != nil
            }
            if readingTurn == nil, !silent { try Task.checkCancellation() }
            if let readingTurn {
                await delivery.stop()
                await card.transition(.completed(summary: "Read by the agent's turn in progress"))
                await recordReceipt(kind: "steered", update: update, message: message, text: prepared.text,
                    reply: "Read by the agent's turn \(readingTurn)")
            } else if silent {
                await delivery.stop()
                await card.transition(.completed(summary: "Ended silently"))
                await recordReceipt(kind: "silence", update: update, message: message, text: prepared.text, reply: "")
            } else if !reply.isEmpty || !imagePaths.isEmpty {
                switch await delivery.finalize(reply: reply, imagePaths: imagePaths) {
                case .held: break
                case .delivered:
                    await recordReceipt(kind: prepared.receiptKind, update: update, message: message, text: prepared.text, reply: reply)
                    await card.transition(.completed(summary: "Reply delivered"))
                    await settleReplyCheckpoint(sessionId: sessionId, runId: turnId.uuidString, verdict: "completed", update: update)
                case .failed(let reason):
                    await recordError(context: "send_reply", error: reason, update: update, message: message, text: text)
                    await card.transition(.failed(reason: "Reply delivery failed: \(reason)"))
                case .outcomeUnknown(let reason):
                    await recordError(context: "send_reply_outcome_unknown", error: reason, update: update, message: message, text: text)
                    await card.transition(.outcomeUnknown(reason: "Reply delivery could not be confirmed: \(reason)"))
                }
            } else {
                await recordError(context: "empty_reply", error: "chat handler returned empty output", update: update, message: message, text: text)
                await card.transition(.failed(reason: "The reply came back empty"))
                await deliverTurnNotice("(the reply came back empty - check the Mac error log)",
                    delivery: delivery, receiptKind: "empty_reply_notice", sendErrorContext: "send_empty_reply_notice",
                    update: update, message: message, text: text)
            }
        } catch is CancellationError {
            let held = await turnCoordinator.shutdownInterruptedTurn(turn: turn)
            interrupted = held
            let failure = ChatCancelFlag.readFailure(ChatCancelFlag.stop(on: turn))
            await settle {
                await delivery.stop()
                await card.transition(.canceled(reason: held ? "Interrupted by shutdown" : failure ?? "Stopped by user"))
                await recordReceipt(kind: held ? "turn_interrupted" : "turn_canceled", update: update, message: message,
                    text: text, reply: held ? "(Telegram turn interrupted by shutdown.)" : "(Telegram turn stopped.)")
            }
        } catch {
            FileHandle.standardError.write(Data("""
                TelegramPollLoop: chat handler failed for update \(update.updateId): \
                \(TurnSecretRedactor.redactText(String(describing: error)))\n
                """.utf8))
            await recordError(context: "chat_handler", error: String(describing: error), update: update, message: message, text: text)
            let notice = Self.chatErrorNotice(for: error)
            await card.transition(.failed(reason: notice))
            var words = ""
            do {
                if let saved = try await TurnRunner.savedReply(dataRoot: dataRoot,
                    sessionId: sessionId, runId: turnId.uuidString), saved.terminalState == .failed { words = saved.output }
            } catch {
                await recordError(context: "saved_partial_read", error: String(describing: error), update: update, message: message, text: text)
            }
            await deliverTurnNotice([words, notice].filter { !$0.isEmpty }.joined(separator: "\n\n"), delivery: delivery, receiptKind: "error_notice",
                sendErrorContext: "send_error_notice", update: update, message: message, text: text)
        }
        await settle { [readBy, silent, interrupted] in
            do {
                if readBy != nil || silent {
                    _ = try await inbox.transition(updateId: update.updateId, from: [.processing],
                        to: .completed, noRecoverableAnswer: true)
                    await turnCoordinator.endUpdateProcessing(update.updateId)
                    return
                }
                let saved = try await retainedAssistantDelivery(for: inbox.claim(updateId: update.updateId))
                let failedBeforeAnswer = try inbox.claim(updateId: update.updateId).failedBeforeAnswer
                let phase = await card.snapshot().state.phase
                _ = try await inbox.transition(updateId: update.updateId, from: [.processing],
                    to: saved == nil && phase == .canceled && !interrupted ? .stopped : saved?.isDelivered == true ? (failedBeforeAnswer
                        ? .failedBeforeAnswer : .completed) : saved?.outcomeUnknown == true ? .sentUnconfirmed : .outcomeUnknown)
            } catch {
                await recordError(context: "queued_update_complete", error: String(describing: error),
                    update: update, message: message, text: text)
            }
            await turnCoordinator.endUpdateProcessing(update.updateId)
        }
        return preparedText
    }

}
