import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ProviderRouter+Admission.swift` | Checked turn admission through the provider routing owner |

extension ProviderRouter {
    nonisolated static func requireUnrejectedAPIKey(_ key: String, providerID: String, dataRoot: URL) throws {
        let receipts = LLMProviderStatusFeed.receipts(dataRoot: dataRoot)
        if receipts.verdict(providerID: providerID, credential: LLMProviderStatusFeed.fingerprint(key)) == .rejected {
            throw ProviderRoutingError.configurationFailed("\(displayName(for: providerID)) rejected this API key at its last check; paste a new key.")
        }
    }

    @discardableResult
    package nonisolated func requireAdmittedRoute(_ route: ModelAdmission, preview: Bool = false) throws -> ModelAdmission {
        guard ProviderToolCapability.transport(providerID: route.provider) != nil else {
            throw LLMError.notConfigured(provider: route.provider)
        }
        let readiness = providerReadiness(id: route.provider, cache: providerConfigCache(for: [route.provider]))
        guard readiness.ready else { throw ProviderRoutingError.configurationFailed(readiness.detail) }
        let models = try checkedCatalogModels(for: route.provider, preview: preview)
        guard let model = Self.listed(route.model, provider: route.provider, in: models) else {
            throw LLMError.modelUnavailable(provider: route.provider, model: route.model)
        }
        guard let effort = route.reasoningEffort else {
            throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
        }
        _ = try Self.normalizeReasoningEffortStatic(effort, model: route.model, providerID: route.provider,
            supportedReasoningEfforts: model.supported_reasoning_efforts)
        if let tier = route.serviceTier, !SERVICE_TIER_OPTIONS.contains(tier) || (tier == "priority" && model.supports_fast != true) {
            throw ProviderRoutingError.configurationFailed("Service tier '\(tier)' is unsupported for \(route.model) on \(route.provider).")
        }
        return Self.binding(route, to: model)
    }

    package nonisolated func capable(_ route: ModelAdmission, preview: Bool = false) -> ModelAdmission {
        let spelling = route.provider == "openrouter" ? route.model
            : FirstPartyModelCatalog.listedSpelling(route.model, providerID: route.provider, dataRoot: dataRoot) ?? route.model
        guard let models = try? checkedCatalogModels(for: route.provider, preview: preview),
              let model = Self.listed(spelling, provider: route.provider, in: models) else { return route }
        return Self.binding(route, to: model)
    }

    private nonisolated static func listed(_ id: String, provider: String, in models: [ProviderModelInfo]) -> ProviderModelInfo? {
        models.first { provider == "openrouter" ? $0.id == id : $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    private nonisolated static func binding(_ route: ModelAdmission, to model: ProviderModelInfo) -> ModelAdmission {
        var route = route
        route.capabilities = ModelAdmission.Capabilities(contextLength: model.context_length, takesImages: model.supports_vision,
            takesTools: model.supports_tools, thinkingLevels: model.supported_reasoning_efforts)
        return route
    }

    public func checkedRouteAdmission(for surface: String, requestedModel: String? = nil,
        requestedReasoningEffort: String? = nil, suppliedModel: String = "", preview: Bool = false) async throws -> TurnRouteAdmission {
        let admission = try await checkedRoutingSnapshot(preview: preview).routeAdmission(for: surface, requestedModel: requestedModel,
            requestedReasoningEffort: requestedReasoningEffort, suppliedModel: suppliedModel)
        try requireAdmittedRoute(admission.modelAdmission, preview: preview)
        return admission
    }
}
