import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `TelegramBot+ModelSelection.swift` | Telegram model menu construction and callback controls. |

extension TelegramBot {
    public func chatModelMenu() async throws -> TelegramModelMenu {
        guard let routing = completenessDeps?.routing else { throw TelegramBotError.notConfigured }
        return try await routing.chatModelMenu()
    }

    public func telegramPlainModelPhrase() async throws -> String {
        let menu = try await chatModelMenu()
        var name = menu.currentModel
        for provider in menu.providers where provider.id == menu.currentProvider {
            for model in provider.models where model.id.caseInsensitiveCompare(menu.currentModel) == .orderedSame {
                let trimmed = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { name = trimmed }
            }
        }
        return TurnSecretRedactor.redactText("\(name) via \(menu.currentProvider)")
    }

    public func saveTelegramModelSelection(
        provider: String,
        model: String,
        turn: Turn
    ) async throws {
        guard let routing = completenessDeps?.routing else {
            throw TelegramBotError.notConfigured
        }
        try await routing.saveModelSelection(provider: provider, model: model, turn: turn)
    }
}
