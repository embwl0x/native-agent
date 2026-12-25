import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TelegramPollLoop+Approvals.swift` | `TelegramPollLoop`: an allowlisted sender's card answers go to the card's matter's Inbox row |

extension TelegramPollLoop {
    func handleApprovalSlashCommand(
        _ command: TelegramApprovalCommand,
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String
    ) async {
        guard let approvalHandler else {
            let reply = "Approval commands are not wired on this Telegram surface."
            do {
                try await Self.defaultSendMessage(token, message.destination, reply)
                await recordReceipt(kind: "approval_unavailable", update: update, message: message, text: text, reply: reply)
            } catch {
                await recordError(context: "send_approval_unavailable", error: String(describing: error), update: update, message: message, text: text)
            }
            return
        }
        let acknowledgement = await approvalHandler.act(command, chatId: message.chatId, messageId: nil, fromUserId: message.fromUserId)
        let reply = TurnSecretRedactor.redactText(acknowledgement)
        do {
            try await Self.defaultSendMessage(token, message.destination, reply)
            await recordReceipt(kind: "approval_decision", update: update, message: message, text: text, reply: reply)
        } catch {
            await recordError(context: "send_approval_decision", error: String(describing: error), update: update, message: message, text: text)
        }
    }

    func handleApprovalCallback(update: TelegramUpdate, parsed: TelegramApprovalCallback, updateInbox: TelegramUpdateInbox) async {
        let admitted = await turnCoordinator.runCommandUntilAdmitted(destination: parsed.destination) { admissionReady in
            admissionReady()
            await resolveApprovalCallback(update: update, parsed: parsed)
            _ = await settleCompletedUpdate(update, updateInbox: updateInbox)
        }
        if !admitted {
            _ = await releaseClaimToPending(update, updateInbox: updateInbox, context: "approval_callback_release")
        }
    }

    private func resolveApprovalCallback(update: TelegramUpdate, parsed: TelegramApprovalCallback) async {
        let authorization = Self.controlAuthorizationDecision(
            allowedChatIds: allowedChatIds, allowedUserIds: allowedUserIds,
            chatId: parsed.chatId, fromUserId: parsed.fromUserId)
        guard authorization != .allowlistEmpty else {
            await recordBlocked(reason: "allowlist_empty_fail_closed", update: update, message: nil, text: nil)
            await answerRecordedCallback(
                parsed.callbackId,
                text: "Telegram allowlist is empty — add an approved sender in settings.",
                context: "approval_allowlist_callback_answer",
                update: update
            )
            return
        }
        guard authorization == .allowed else {
            await recordBlocked(reason: "not_allowlisted", update: update, message: nil, text: nil)
            await answerRecordedCallback(
                parsed.callbackId,
                text: "This is the owner's control; your Telegram sender must be allowlisted.",
                context: "approval_unauthorized_callback_answer",
                update: update
            )
            return
        }
        guard let approvalHandler else {
            await answerRecordedCallback(
                parsed.callbackId,
                text: "Approval commands are not wired.",
                context: "approval_unavailable_callback_answer",
                update: update
            )
            return
        }
        guard await turnCoordinator.claimCallback(parsed.callbackId) else {
            await answerRecordedCallback(
                parsed.callbackId,
                text: "This approval callback was already handled.",
                context: "approval_duplicate_callback_answer",
                update: update
            )
            return
        }
        let acknowledgement = await approvalHandler.act(parsed.command, chatId: parsed.chatId, messageId: parsed.messageId,
                                                   fromUserId: parsed.fromUserId)
        let reply = TurnSecretRedactor.redactText(acknowledgement)
        await answerRecordedCallback(parsed.callbackId, text: reply, context: "approval_callback_answer", update: update)
    }
}
