import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+Commands.swift` | Verified Telegram slash admission and checked command dispatch. |

extension TelegramPollLoop {
    func telegramTurn(message: TelegramMessage, session: String? = nil, run: String = UUID().uuidString,
                      id: String = Turn.mintID()) -> Turn {
        var turn = Turn(dataRoot: dataRoot, id: id, run: run, session: session)
        turn.verifiedSessionID = session
        let sender = message.fromUserId.map(String.init)
        let owner = TelegramConfig.ownerUserId(allowedChatIds: allowedChatIds, allowedUserIds: allowedUserIds).map(String.init)
        turn.envelope = TurnEnvelope(surface: "telegram", verifiedChatId: String(message.chatId),
            verifiedUserId: sender,
            deliveryRoute: .init(surface: "telegram", destinationId: String(message.chatId),
                threadId: message.destination.threadId.map(String.init), requesterUserId: sender),
            senderIsNotOwner: sender != nil && owner != nil ? sender != owner : nil)
        return turn
    }
    func handleControlHandoff(update: TelegramUpdate, message: TelegramMessage, text: String,
                              admissionReady: @escaping @Sendable () -> Void) async {
        let (settlement, card) = await turnCoordinator.requestControlHandoff(destination: message.destination)
        await revokeDriverControl()
        admissionReady()
        let outcome = await settlement.value
        let activity = await card?.snapshot().state.activities.last(where: { !$0.phase.isTerminal })?.detail
        let reply = UserMessageIntentSignals.controlHandoffReply(lastActivity: activity)
            + (outcome == .outcomeUnknown ? " Turn cancellation is not yet confirmed." : "")
        await sendCommandReply(reply, kind: "control_handoff", update: update, message: message, text: text)
    }

    func handleSlashCommand(
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        admissionReady: @Sendable () -> Void
    ) async -> Bool {
        let turn = Turn(dataRoot: dataRoot).with(\.envelope, TurnEnvelope(surface: "telegram", verifiedChatId: String(message.chatId),
            verifiedUserId: message.fromUserId.map(String.init), commandSignatureVerified: nil,
            workIdentity: "telegram:command:\(botIdentity):\(update.updateId)"))
        return await handleAdmittedSlashCommand(update: update, message: message, text: text, turn: turn,
            admissionReady: admissionReady)
    }

    private func handleAdmittedSlashCommand(
        update: TelegramUpdate, message: TelegramMessage, text: String, turn: Turn,
        admissionReady: @Sendable () -> Void
    ) async -> Bool {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") else {
            return false
        }

        guard let parsed = TelegramCommandRegistry.parse(text: text) else {
            FileHandle.standardError.write(
                Data("TelegramPollLoop: unsupported slash command for update \(update.updateId)\n".utf8)
            )
            await recordBlocked(reason: "unsupported_slash_command", update: update, message: message, text: text)
            return false
        }

        if let approvalCommand = TelegramApprovalCommand.parse(command: parsed) {
            await handleApprovalSlashCommand(
                approvalCommand,
                update: update,
                message: message,
                text: text
            )
            return false
        }

        switch parsed.definition.handler {
        case .stop:
            let settlement = await requestLiveTurnStop(destination: message.destination)
            let outcome = await settlement.value
            switch outcome {
            case .confirmed:
                await recordReceipt(
                    kind: "slash_stop_confirmed",
                    update: update,
                    message: message,
                    text: text,
                    reply: "Stopped."
                )
            case .outcomeUnknown:
                await recordReceipt(
                    kind: "slash_stop_outcome_unknown",
                    update: update,
                    message: message,
                    text: text,
                    reply: "I asked it to stop but could not confirm it did — check the Mac app if it keeps going."
                )
            case .notRunning:
                await sendCommandReply(
                    "Nothing is running right now.",
                    kind: "slash_reply",
                    update: update,
                    message: message,
                    text: text
                )
            }
            return false

        case .retry:
            return await handleRetryCommand(args: parsed.rawName == "again" ? ["again"] : parsed.args, update: update, message: message, text: text,
                admissionReady: admissionReady)

        case .sessions, .resume:
            await handleExistingBotCommand(parsed: parsed, update: update, message: message, text: text, turn: turn)
            return false

        case .status:
            if await refreshLiveTurnCard(destination: message.destination) {
                await recordReceipt(
                    kind: "slash_status_card_refresh",
                    update: update,
                    message: message,
                    text: text,
                    reply: "Refreshed the card above."
                )
            } else {
                let reply = await buildStatusReply(destination: message.destination)
                await sendCommandReply(reply, kind: "slash_reply", update: update, message: message, text: text)
            }
            return false

        case .model where parsed.args.isEmpty:
            await handleModelMenuCommand(update: update, message: message, text: text, turn: turn)
            return false

        case .approve, .deny:
            await sendCommandReply(
                "\(parsed.definition.usage) is required.",
                kind: "approval_usage",
                update: update,
                message: message,
                text: text
            )
            return false

        default:
            await handleExistingBotCommand(parsed: parsed, update: update, message: message, text: text, turn: turn)
            return false
        }
    }

    private func handleExistingBotCommand(
        parsed: TelegramParsedSlashCommand,
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        turn: Turn,
        admissionReady: @Sendable () -> Void = {}
    ) async {
        do {
            let outcome = try await bot.dispatchSwiftSlashCommandDetailed(
                parsed,
                destination: message.destination,
                fromUserId: message.fromUserId,
                chatType: message.chatType, turn: turn
            )
            admissionReady()
            if let reply = outcome.reply {
                await sendCommandReply(reply, kind: "slash_reply", update: update, message: message, text: text)
                outcome.afterReplySent?()
            } else {
                FileHandle.standardError.write(
                    Data("TelegramPollLoop: unhandled slash command \(parsed.rawName)\n".utf8)
                )
                await recordBlocked(reason: "unsupported_slash_command", update: update, message: message, text: text)
            }
        } catch {
            admissionReady()
            FileHandle.standardError.write(
                Data("TelegramPollLoop: update \(update.updateId) failed: \(TurnSecretRedactor.redactText(String(describing: error)))\n".utf8)
            )
            let description = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            if !(error is CancellationError), !Task.isCancelled {
                await sendCommandReply("/\(parsed.rawName) unavailable: \(TurnSecretRedactor.redactText(description))",
                    kind: "slash_error", update: update, message: message, text: text)
            }
            await recordError(context: "slash_command", error: String(describing: error), update: update, message: message, text: text)
        }
    }

    func sendCommandReply(
        _ reply: String,
        kind: String,
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String
    ) async {
        do {
            try await Self.defaultSendMessage(token, message.destination, reply)
            await recordReceipt(kind: kind, update: update, message: message, text: text, reply: reply)
        } catch {
            FileHandle.standardError.write(
                Data("""
                    TelegramPollLoop: command reply send failed for update \(update.updateId): \
                    \(TurnSecretRedactor.redactText(String(describing: error)))\n
                    """.utf8)
            )
            await recordError(context: "send_command_reply", error: String(describing: error), update: update, message: message, text: text)
        }
    }

    func runCommandDetached(
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        updateInbox: TelegramUpdateInbox
    ) async {
        let loop = self
        let command = TelegramCommandRegistry.parse(text: text)
        let isStop = command?.definition.handler == .stop
            || UserMessageIntentSignals.isControlHandoff(text)
        let admitted = await turnCoordinator.runCommandUntilAdmitted(destination: isStop ? nil : message.destination) { admissionReady in
            let transferred: Bool
            let requiresSender: Bool
            switch command?.definition.handler {
            case .help, .sessions, .provider, .brain, .tools: requiresSender = false
            case .persona where command?.args.isEmpty == true: requiresSender = false
            case nil: requiresSender = UserMessageIntentSignals.isControlHandoff(text)
            default: requiresSender = true
            }
            if requiresSender, !loop.isAllowlistedControl(chatId: message.chatId, fromUserId: message.fromUserId) {
                admissionReady()
                await loop.sendCommandReply("This is the owner's control; your Telegram sender must be allowlisted.",
                    kind: "control_refused", update: update, message: message, text: text)
                transferred = false
            } else if UserMessageIntentSignals.isControlHandoff(text) {
                await loop.handleControlHandoff(
                    update: update, message: message, text: text, admissionReady: admissionReady
                )
                transferred = false
            } else if let parsed = command,
                      parsed.definition.handler == .resume ||
                      parsed.definition.handler == .new ||
                        (parsed.definition.name == "session" && ["new", "reset", "clear"].contains(parsed.args.first?.lowercased() ?? "")) {
                await loop.handleExistingBotCommand(
                    parsed: parsed, update: update, message: message, text: text,
                    turn: loop.telegramTurn(message: message),
                    admissionReady: admissionReady
                )
                transferred = false
            } else {
                if command?.definition.handler != .retry { admissionReady() }
                transferred = await loop.handleSlashCommand(
                    update: update, message: message, text: text, admissionReady: admissionReady
                )
            }
            guard !transferred else { return }
            _ = await loop.settleCompletedUpdate(update, updateInbox: updateInbox, message: message, text: text)
        }
        if !admitted {
            await settle {
                do {
                    _ = try await updateInbox.transition(
                        updateId: update.updateId, from: [.processing], to: .pending
                    )
                } catch {
                    await loop.recordError(context: "command_admission_release", error: String(describing: error), update: update)
                }
                await loop.turnCoordinator.endUpdateProcessing(update.updateId)
            }
        }
    }

    func settleCompletedUpdate(
        _ update: TelegramUpdate,
        updateInbox: TelegramUpdateInbox,
        message: TelegramMessage? = nil,
        text: String? = nil
    ) async -> Result<TelegramUpdateClaim, Error> {
        await settle {
            let result: Result<TelegramUpdateClaim, Error>
            do {
                result = .success(try await updateInbox.transition(updateId: update.updateId, from: [.processing], to: .completed))
            } catch {
                await recordError(context: "update_inbox_complete", error: String(describing: error), update: update, message: message, text: text)
                result = .failure(error)
            }
            await turnCoordinator.endUpdateProcessing(update.updateId)
            return result
        }
    }
}
