import Foundation
import NativeAgentShared
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `TelegramPollLoop+ModelCommands.swift` | Verified model menu commands, callback admission and model selection. |

extension TelegramPollLoop {
    func handleModelSelectionCallback(update: TelegramUpdate, callback: JSONValue) async -> Bool {
        guard let parsed = TelegramModelSelectionCallback(callback) else { return false }
        let authorization = Self.controlAuthorizationDecision(
            allowedChatIds: allowedChatIds, allowedUserIds: allowedUserIds,
            chatId: parsed.chatId, fromUserId: parsed.fromUserId)
        guard authorization != .allowlistEmpty else {
            await recordBlocked(reason: "allowlist_empty_fail_closed", update: update, message: nil, text: nil)
            await answerRecordedCallback(parsed.callbackId, text: "Telegram allowlist is empty — add an approved sender in settings.",
                context: "model_callback_answer", update: update)
            return true
        }
        guard authorization == .allowed else {
            await recordBlocked(reason: "not_allowlisted", update: update, message: nil, text: nil)
            await answerRecordedCallback(parsed.callbackId, text: "This is the owner's control; your Telegram sender must be allowlisted.",
                context: "model_callback_answer", update: update)
            return true
        }

        let turn = Turn(dataRoot: dataRoot).with(\.envelope, TurnEnvelope(surface: "telegram", verifiedChatId: String(parsed.chatId),
            verifiedUserId: parsed.fromUserId.map(String.init), commandSignatureVerified: nil,
            workIdentity: "telegram:callback:\(botIdentity):\(parsed.callbackId)"))
        return await dispatchAuthenticatedModelSelection(parsed, update: update, turn: turn)
    }

    private func dispatchAuthenticatedModelSelection(_ parsed: TelegramModelSelectionCallback, update: TelegramUpdate, turn: Turn) async -> Bool {
        let menu: TelegramModelMenu
        do { menu = try await bot.telegramModelMenuForSurface("telegram") }
        catch {
            await answerRecordedCallback(parsed.callbackId, text: "Model menu unavailable: \(error.localizedDescription)",
                context: "model_callback_answer", update: update)
            return true
        }
        let providers = menu.providers

        switch parsed.action {
        case .providers:
            do {
                let presentation = try await bot.modelPickerPresentation("providers", menu: menu, turn: turn)
                try await Self.defaultEditMessageTextWithReplyMarkup(
                    token,
                    parsed.chatId,
                    parsed.messageId,
                    presentation.text,
                    presentation.markup
                )
                await answerRecordedCallback(parsed.callbackId, text: "Choose a provider.", context: "model_callback_answer", update: update)
            } catch {
                await answerRecordedCallback(parsed.callbackId, text: "Could not update model menu.", context: "model_callback_answer", update: update)
                await recordError(context: "model_menu_callback_edit", error: String(describing: error), update: update, message: nil, text: nil)
            }
            return true

        case .provider(let key):
            let matches = providers.indices.filter {
                TelegramModelSelectionCallback.selectionKey(providers[$0].id) == key
            }
            guard matches.count == 1, let providerIndex = matches.first else {
                await answerRecordedCallback(parsed.callbackId, text: "That provider is no longer available.", context: "model_callback_answer", update: update)
                return true
            }
            if let issue = providers[providerIndex].catalogIssue {
                await answerRecordedCallback(parsed.callbackId, text: "Model catalog unavailable: \(issue)", context: "model_callback_answer", update: update)
                return true
            }
            do {
                let presentation = try await bot.modelPickerPresentation("models", menu: menu, providerId: providers[providerIndex].id, turn: turn)
                try await Self.defaultEditMessageTextWithReplyMarkup(
                    token,
                    parsed.chatId,
                    parsed.messageId,
                    presentation.text,
                    presentation.markup
                )
                await answerRecordedCallback(parsed.callbackId, text: "Choose a model.", context: "model_callback_answer", update: update)
            } catch {
                await answerRecordedCallback(parsed.callbackId, text: "Could not open model list.", context: "model_callback_answer", update: update)
                await recordError(context: "model_provider_callback_edit", error: String(describing: error), update: update, message: nil, text: nil)
            }
            return true

        case .model(let providerKey, let modelKey):
            let matchingProviders = providers.filter {
                TelegramModelSelectionCallback.selectionKey($0.id) == providerKey
            }
            guard matchingProviders.count == 1, let provider = matchingProviders.first else {
                await answerRecordedCallback(parsed.callbackId, text: "That provider is no longer available.", context: "model_callback_answer", update: update)
                return true
            }
            if let issue = provider.catalogIssue {
                await answerRecordedCallback(parsed.callbackId, text: "Model catalog unavailable: \(issue)", context: "model_callback_answer", update: update)
                return true
            }
            let models = provider.models.filter {
                TelegramModelSelectionCallback.selectionKey($0.id) == modelKey
            }
            guard models.count == 1, let model = models.first else {
                await answerRecordedCallback(parsed.callbackId, text: "That model is no longer available.", context: "model_callback_answer", update: update)
                return true
            }
            let presentation: (text: String, markup: JSONValue)
            do {
                presentation = try await bot.modelPickerPresentation("selected", menu: menu, providerId: provider.id, modelId: model.id, turn: turn)
                try Task.checkCancellation()
                try await bot.saveTelegramModelSelection(surface: "telegram", provider: provider.id, model: model.id, turn: turn)
            } catch {
                let reply = "Failed to set Telegram model: \(TurnSecretRedactor.redactText(String(describing: error)))"
                await answerRecordedCallback(parsed.callbackId, text: reply, context: "model_callback_answer", update: update)
                await recordError(context: "model_selection_callback_save", error: String(describing: error), update: update)
                return true
            }
            do {
                try await Self.defaultEditMessageTextWithReplyMarkup(token, parsed.chatId, parsed.messageId, presentation.text, presentation.markup)
                await answerRecordedCallback(parsed.callbackId, text: "Chat model set to \(model.id).", context: "model_callback_answer", update: update)
            } catch {
                await answerRecordedCallback(parsed.callbackId, text: "Chat model saved. Could not update model menu.",
                    context: "model_callback_answer", update: update)
                await recordError(context: "model_menu_callback_edit", error: String(describing: error), update: update)
            }
            return true
        }
    }

    func handleModelMenuCommand(
        update: TelegramUpdate,
        message: TelegramMessage,
        text: String,
        turn: Turn
    ) async {
        let menu: TelegramModelMenu
        do { menu = try await bot.telegramModelMenuForSurface("telegram") }
        catch {
            await sendCommandReply("Model menu unavailable: \(error.localizedDescription)",
                kind: "model_menu_unavailable", update: update, message: message, text: text)
            return
        }
        let presentation: (text: String, markup: JSONValue)
        do {
            presentation = try await bot.modelPickerPresentation("providers", menu: menu, turn: turn)
        } catch {
            await recordError(context: "model_menu_part", error: String(describing: error), update: update, message: message, text: text)
            if !Task.isCancelled {
                await sendCommandReply(
                    "Telegram model picker failed: \(TurnTraceRedactor.redactText(error.localizedDescription))",
                    kind: "model_menu_part_failed", update: update, message: message, text: text
                )
            }
            return
        }
        do {
            try await Self.defaultSendMessageWithReplyMarkup(
                token,
                message.destination,
                presentation.text,
                presentation.markup
            )
            await recordReceipt(
                kind: "model_menu",
                update: update,
                message: message,
                text: text,
                reply: "telegram model provider menu"
            )
        } catch {
            FileHandle.standardError.write(
                Data("""
                    TelegramPollLoop: model menu send failed for update \(update.updateId): \
                    \(TurnSecretRedactor.redactText(String(describing: error)))\n
                    """.utf8)
            )
            await recordError(context: "send_model_menu", error: String(describing: error), update: update, message: message, text: text)
        }
    }
}
