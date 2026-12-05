import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
// Blueprint: | `SwiftNativeTelegramBot+ModelSelection.swift` | Telegram model menu construction and callback controls. |

extension SwiftNativeTelegramBot {
    public func telegramModelMenuForSurface(_ surface: String = "telegram") async throws -> TelegramModelMenu {
        guard let routing = completenessDeps?.routing else { throw TelegramBotError.notConfigured }
        return try await routing.modelMenuForSurface(surface)
    }

    public func telegramPlainModelPhrase(_ surface: String = "telegram") async throws -> String {
        let menu = try await telegramModelMenuForSurface(surface)
        var name = menu.currentModel
        for provider in menu.providers where TelegramModelMenu.providerIDsMatch(provider.id, menu.currentProvider) {
            for model in provider.models where model.id.caseInsensitiveCompare(menu.currentModel) == .orderedSame {
                let trimmed = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { name = trimmed }
            }
        }
        return TurnSecretRedactor.redactText("\(name) via \(menu.currentProvider)")
    }

    public func saveTelegramModelSelection(
        surface: String = "telegram",
        provider: String?,
        model: String,
        turn: Turn
    ) async throws {
        guard let routing = completenessDeps?.routing else {
            throw TelegramBotError.notConfigured
        }
        try await routing.saveModelSelection(surface: surface, provider: provider, model: model, turn: turn)
    }
}
