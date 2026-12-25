import Foundation
import NativeAgentShared
import ProviderRouting
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
// Blueprint: | `TelegramProviderRoutingBridge.swift` | The shared Chat model and account catalog for Telegram. |

public struct TelegramProviderRoutingBridge: Sendable {
    let routing: ProviderRouter
    let choose: @Sendable (_ setting: String, _ value: JSONValue, _ turn: Turn) async throws -> Void

    public init(routing: ProviderRouter,
                choose: @escaping @Sendable (String, JSONValue, Turn) async throws -> Void) {
        self.routing = routing
        self.choose = choose
    }

    public func saveModelSelection(provider: String, model: String, turn: Turn) async throws {
        try await choose("model", .string(InlineInteractionRegistry.modelOptionID(providerID: provider, modelID: model)), turn)
    }

    public func chatModelMenu() async throws -> TelegramModelMenu {
        let snapshot = try await routing.checkedProviderSnapshot()
        let surface = ProviderSurfaceGroups.chat.id
        let providers = snapshot.providers
        guard let preference = snapshot.routing.preferences[surface],
              let currentProvider = snapshot.routing.activeProviders[surface] else {
            throw ProviderRoutingError.configurationFailed("The Chat route is unavailable. Read Providers to repair routing.")
        }
        let choices = providers.filter { Self.isSelectableProvider($0, currentProvider: currentProvider) }.map { provider in
            let isCurrent = provider.id == currentProvider
            let models: [TelegramModelChoice]
            var issue: String?
            do {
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
        if provider.id == currentProvider { return true }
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
