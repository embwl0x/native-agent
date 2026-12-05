import Foundation
import NativeAgentShared
import ProviderRouting
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
// Blueprint: | `TelegramProviderRoutingBridge.swift` | Checked provider routing and account catalog for Telegram model selection. |

public struct TelegramProviderRoutingBridge: Sendable {
    let routing: SwiftNativeProviderRouting
    let dataRoot: URL
    let choose: @Sendable (_ setting: String, _ value: JSONValue, _ turn: Turn) async throws -> Void

    public init(routing: SwiftNativeProviderRouting, dataRoot: URL,
                choose: @escaping @Sendable (String, JSONValue, Turn) async throws -> Void) {
        self.routing = routing
        self.dataRoot = dataRoot
        self.choose = choose
    }

    public func saveModelConfig(surface: String, key: String, value: String, turn: Turn) async throws {
        let sender = try TelegramCommandSender(turn: turn, dataRoot: dataRoot)
        try sender.requireOwner()
        guard surface == "telegram" else { throw TelegramBotError.invalidRequest }
        switch key {
        case "reasoning_effort":
            try await choose("thinking", .string(value), sender.turn)
        case "service_tier":
            guard ["priority", "default"].contains(value) else { throw TelegramBotError.invalidRequest }
            try await choose("fast", .bool(value == "priority"), sender.turn)
        default:
            throw TelegramBotError.invalidRequest
        }
    }

    public func saveModelSelection(surface: String, provider: String?, model: String, turn: Turn) async throws {
        let sender = try TelegramCommandSender(turn: turn, dataRoot: dataRoot)
        try sender.requireOwner()
        guard surface == "telegram" else { throw TelegramBotError.invalidRequest }
        let route = try await checkedRoute(for: surface)
        let selected = provider ?? route.currentProvider
        try await choose("model", .string(InlineInteractionRegistry.modelOptionID(providerID: selected, modelID: model)), sender.turn)
    }

    private func checkedRoute(for surface: String) async throws -> (providers: [Provider], preference: SurfacePreference, currentProvider: String) {
        let snapshot = try await routing.checkedProviderSnapshot()
        guard let preference = snapshot.routing.preferences[surface],
              let currentProvider = snapshot.routing.activeProviders[surface] else {
            throw ProviderRoutingError.configurationFailed("The checked \(surface) route is unavailable. Read Providers to repair routing.")
        }
        return (snapshot.providers, preference, currentProvider)
    }

    public func modelMenuForSurface(_ surface: String) async throws -> TelegramModelMenu {
        let (providers, preference, currentProvider) = try await checkedRoute(for: surface)
        let choices = providers.filter { Self.isSelectableProvider($0, currentProvider: currentProvider) }.map { provider in
            let isCurrent = TelegramModelMenu.providerIDsMatch(provider.id, currentProvider)
            let models: [TelegramModelChoice]
            var issue: String?
            do {
                // The menu holds the rows this slot may hold (`ModelSlot.mayHold`): offered ones, and the model it holds now.
                let held = isCurrent ? preference.model : nil
                models = try routing.checkedCatalogModels(for: provider.id).filter {
                    ModelSlot.mayHold($0.id, row: $0, savedInSlot: held)
                }.map { model in
                    TelegramModelChoice(id: model.id, name: model.name,
                        isCurrent: isCurrent && model.id == preference.model,
                        supportedReasoningEfforts: model.supported_reasoning_efforts,
                        supportsFast: model.supports_fast)
                }
            } catch {
                models = []
                issue = error.localizedDescription
            }
            if models.isEmpty, issue == nil, case .object(let extras)? = provider.extras, let note = extras["models_note"]?.stringValue {
                issue = "No models to choose yet: " + note
            }
            return TelegramModelProviderChoice(id: provider.id,
                displayName: provider.displayName ?? provider.id, isCurrent: isCurrent,
                models: models, catalogIssue: issue)
        }
        return TelegramModelMenu(surface: surface, currentModel: preference.model,
            currentProvider: currentProvider, providers: choices)
    }

    private static func isSelectableProvider(_ provider: Provider, currentProvider: String) -> Bool {
        if provider.id == "codex" { return true }
        if TelegramModelMenu.providerIDsMatch(provider.id, currentProvider) { return true }
        if provider.configured == true || provider.active == true { return true }
        if case .object(let obj)? = provider.oauthStatus,
           case .string(let state)? = obj["state"],
           state == "ready" {
            return true
        }
        if case .object(let extras)? = provider.extras,
           case .object(let status)? = extras["auth_status"],
           case .string(let state)? = status["state"],
           state == "ready" {
            return true
        }
        return false
    }


}
