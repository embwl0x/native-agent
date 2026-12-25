import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ProviderRouter+Admission.swift` | Checked turn admission through the provider routing owner, and whether the mind has anything to think with now: an account, a model, and neither held |

extension ProviderRouter {
    nonisolated static func requireUnrejectedAPIKey(_ key: String, providerID: String, dataRoot: URL) throws {
        let receipts = LLMProviderStatusFeed.receipts(dataRoot: dataRoot)
        if receipts.verdict(providerID: providerID, credential: LLMProviderStatusFeed.fingerprint(key)) == .rejected {
            throw ProviderRoutingError.configurationFailed("\(displayName(for: providerID)) rejected this API key at its last check; paste a new key.")
        }
    }

    @discardableResult
    package nonisolated func requireAdmittedRoute(_ route: ModelAdmission, preview: Bool = false) throws -> ModelAdmission {
        guard let profile = ProviderRegistry.profiles.first(where: { $0.id == route.provider }) else {
            throw LLMError.notConfigured(provider: route.provider)
        }
        let readiness = providerReadiness(id: route.provider, cache: providerConfigCache(for: [route.provider]))
        guard readiness.ready else {
            let failure = ProviderRoutingError.configurationFailed(readiness.detail)
            guard ["needs_key", "needs_oauth", "needs_credentials", "rejected"].contains(readiness.state) else { throw failure }
            throw ProviderFailure.Diagnostic(cause: .authExpired, detail: readiness.detail, repair: failure.repair)
        }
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
        return Self.binding(route, to: model, profile: profile)
    }

    package nonisolated func capable(_ route: ModelAdmission, preview: Bool = false) -> ModelAdmission {
        let spelling = route.provider == "openrouter" ? route.model
            : FirstPartyModelCatalog.listedSpelling(route.model, providerID: route.provider, dataRoot: dataRoot) ?? route.model
        guard let profile = ProviderRegistry.profiles.first(where: { $0.id == route.provider }),
              let models = try? checkedCatalogModels(for: route.provider, preview: preview),
              let model = Self.listed(spelling, provider: route.provider, in: models) else { return route }
        return Self.binding(route, to: model, profile: profile)
    }

    nonisolated static func listed(_ id: String, provider: String, in models: [ProviderModelInfo]) -> ProviderModelInfo? {
        let modelID = provider == "deepseek" ? FirstPartyModelCatalog.deepSeekModelID(id) : id
        return models.first { provider == "openrouter" ? $0.id == modelID : $0.id.caseInsensitiveCompare(modelID) == .orderedSame }
    }

    private nonisolated static func binding(_ route: ModelAdmission, to model: ProviderModelInfo,
                                            profile: ProviderRegistry.ProviderProfile) -> ModelAdmission {
        var route = route
        route.capabilities = ModelAdmission.Capabilities(contextLength: model.context_length,
            takesImages: model.supports_vision && profile.capabilities.carriesImages,
            toolWire: model.supports_tools ? profile.toolWire : .textMarkers, thinkingLevels: model.supported_reasoning_efforts)
        return route
    }

    package enum Thinking: Sendable {
        case ready(ModelAdmission)
        case held(String)

        package var admission: ModelAdmission? {
            if case .ready(let route) = self { return route }
            return nil
        }
    }

    package func thinking(with surface: String) async -> Thinking {
        var route: ModelAdmission?
        do {
            let chosen = try await checkedRoutingSnapshot().routeAdmission(for: surface).modelAdmission
            route = chosen
            let checked = try requireAdmittedRoute(chosen)
            if let hold = ProviderHolds.at(dataRoot).holding(provider: chosen.provider, model: chosen.model) {
                return .held(hold.why(model: chosen.model))
            }
            return .ready(checked)
        } catch {
            let model = route?.model ?? ""
            let hold = ProviderHold(admitting: error, provider: route?.provider ?? "", model: model)
            if let hold { return .held(hold.why(model: model)) }
            nativeLog("The model for %@ could not be checked: %@", surface, error.localizedDescription)
            return .held(error.localizedDescription)
        }
    }

    public func checkedRouteAdmission(for surface: String) async throws -> TurnRouteAdmission {
        let admission = try await checkedRoutingSnapshot().routeAdmission(for: surface)
        try requireAdmittedRoute(admission.modelAdmission)
        return admission
    }
}
