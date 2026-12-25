import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `ProviderRouter+RouteDerivation.swift` | ProviderRouter effective route derivation, provider accounts and context limits |

extension ProviderRouter {
    func routingSnapshot(
        surfaces: [String: JSONValue],
        activeProviders: [String: String],
        soleConnectedRoute: String?,
        configCache: ProviderConfigCache?,
        revision: Double = 0, preview: Bool = false
    ) throws -> ProviderRoutingSnapshot {
        var choices = surfaces, accounts = activeProviders
        let pin = choices.removeValue(forKey: "telegram")?.objectValue
        let account = accounts.removeValue(forKey: "telegram")
        let inputs = prepareRoutingSnapshot(
            surfaces: choices, activeProviders: accounts, soleConnectedRoute: soleConnectedRoute,
            configCache: configCache, preview: preview
        )
        let groups = resolveRoutingGroups(inputs)
        let chat = groups.chatTuple
        let model = pin?["model"]?.stringValue.trimmedNonEmpty ?? chat.model
        let effort = pin?["reasoningEffort"]?.stringValue.trimmedNonEmpty?.lowercased() ?? chat.effort
        let tier = pin?["serviceTier"]?.stringValue.trimmedNonEmpty?.lowercased() ?? chat.serviceTier
        let previous = CanonicalTuple(model: model, effort: effort, serviceTier: tier, provider: account ?? chat.provider)
        return resolveSurfaceRoutes(inputs, groups: groups, revision: revision, telegramPinDiffers: previous != chat)
    }

    private final class RoutingSnapshotInputs {
        let saved: (models: JSONValue, efforts: JSONValue, tiers: JSONValue, routes: [String: String])
        let effective: (models: JSONValue, efforts: JSONValue, tiers: JSONValue, routes: [String: String])
        let catalogs: (accounts: [String: [CodexAccountModelCatalog.Model]], openRouter: [ProviderModelInfo]?, faults: [String: String])
        let retiredPickSurfaces: Set<String>
        let unusablePicks: [String: String]
        let chatRoute: String?
        let savedDefaults: [String: String]

        init(
            saved: (JSONValue, JSONValue, JSONValue, [String: String]),
            effective: (JSONValue, JSONValue, JSONValue, [String: String]),
            catalogs: ([String: [CodexAccountModelCatalog.Model]], [ProviderModelInfo]?, [String: String]),
            retiredPickSurfaces: Set<String>, unusablePicks: [String: String], chatRoute: String?,
            savedDefaults: [String: String]
        ) {
            self.saved = saved
            self.effective = effective
            self.catalogs = catalogs
            self.retiredPickSurfaces = retiredPickSurfaces
            self.unusablePicks = unusablePicks
            self.chatRoute = chatRoute
            self.savedDefaults = savedDefaults
        }
    }

    private func prepareRoutingSnapshot(
        surfaces: [String: JSONValue], activeProviders: [String: String], soleConnectedRoute: String?,
        configCache: ProviderConfigCache?, preview: Bool
    ) -> RoutingSnapshotInputs {
        let surfacesFile = JSONValue.object(surfaces)
        let (parsedSurfaceModels, parsedSurfaceEfforts, parsedSurfaceServiceTiers) = Self.parseSurfacesFile(surfacesFile)
        let account = CodexAccountModelCatalog(dataRoot: dataRoot, preview: preview)
        let accountCatalogs = ["codex": account.models(providerID: "codex"), "openai_oauth_direct": account.models(providerID: "openai_oauth_direct")]
        let moonshot = catalogRows("moonshot")
        let openRouter = catalogRows("openrouter")
        var catalogFaults: [String: String] = [:]
        for route in Set(activeProviders.values).union(soleConnectedRoute.map { [$0] } ?? []) {
            if CodexAccountModelCatalog.isAccountBackedProvider(route),
               let fault = account.fault {
                catalogFaults[route] = fault
            }
            if Self.normalizeProviderId(route) == "moonshot", let fault = moonshot.fault {
                catalogFaults[route] = fault
            }
            if Self.normalizeProviderId(route) == "openrouter", let fault = openRouter.fault {
                catalogFaults[route] = fault
            }
        }
        let openRouterCatalog = openRouter.fault == nil ? openRouter.rows : nil
        var cachedModelIDs = accountCatalogs.mapValues { Set($0.map { $0.id.lowercased() }) }
        if moonshot.fault == nil {
            cachedModelIDs["moonshot"] = Set(moonshot.rows.map { $0.id.lowercased() })
        }
        let retiredCandidates = Self.surfacesWithRetiredPicks(
            parsedSurfaceModels, accountModels: cachedModelIDs, dataRoot: dataRoot
        ) {
            [weak self] surface, model in
            ProviderSurfaceGroups.savedProvider(for: surface, in: activeProviders)
                ?? self?.inferProviderForModel(model)
        }
        let retiredPickSurfaces = Set(retiredCandidates.filter {
            let route = ProviderSurfaceGroups.savedProvider(for: $0, in: activeProviders) ?? soleConnectedRoute
            return route.flatMap { catalogFaults[$0] } == nil
        })
        var unusablePicks: [String: String] = [:]
        if case .object(let parsed) = parsedSurfaceModels {
            for surface in retiredPickSurfaces {
                guard case .string(let unusable)? = parsed[surface] else { continue }
                let route = ProviderSurfaceGroups.savedProvider(for: surface, in: activeProviders)
                if let route, FirstPartyModelCatalog.routeListsUnrunnable(unusable, providerID: route, dataRoot: dataRoot) {
                    unusablePicks[surface] = """
                        \(FirstPartyModelDiscovery.providerName(route)) lists \(unusable), but this build does not know how to run it, so an \
                        available model must be chosen in Providers.
                        """
                } else if FirstPartyModelCatalog.descriptor(for: unusable) == nil {
                    unusablePicks[surface] = "Your model, \(unusable), is no longer offered, so an available model must be chosen in Providers."
                } else if let route {
                    unusablePicks[surface] = "\(unusable) isn't offered on \(Self.displayName(for: route)), so an available model must be chosen in Providers."
                } else {
                    unusablePicks[surface] = "\(unusable) isn't offered, so an available model must be chosen in Providers."
                }
            }
        }
        let surfaceModels = Self.dropping(retiredPickSurfaces, from: parsedSurfaceModels)
        let surfaceEfforts = Self.dropping(retiredPickSurfaces, from: parsedSurfaceEfforts)
        let surfaceServiceTiers = Self.dropping(retiredPickSurfaces, from: parsedSurfaceServiceTiers)
        let routesBeforeRetirement = activeProviders
        let activeProviders = activeProviders.filter {
            $0.key == "chat" || !retiredPickSurfaces.contains($0.key)
        }
        let chatRoute = activeProviders["chat"] ?? soleConnectedRoute
        var savedDefaults: [String: String] = [:]
        var unavailable: [String: String] = [:]
        for route in Set(routesBeforeRetirement.values).union(chatRoute.map { [$0] } ?? []) {
            guard let saved = configuredDefaultModel(route, cache: configCache) else { continue }
            let missing: Bool
            if let models = accountCatalogs[route] {
                missing = !models.isEmpty && !models.contains { $0.id == saved }
            } else if route == "moonshot" {
                missing = !moonshot.rows.isEmpty && !moonshot.rows.contains { $0.id.caseInsensitiveCompare(saved) == .orderedSame }
            } else {
                let models = route == "openrouter" ? openRouter.rows : catalogRows(route, preview: preview).rows
                missing = !models.isEmpty && !models.contains { $0.id == saved }
                    && FirstPartyModelCatalog.listedSpelling(saved, providerID: route, dataRoot: dataRoot) == nil
            }
            if missing { unavailable[route] = saved }
            else { savedDefaults[route] = saved }
        }
        for (surface, route) in activeProviders.merging(chatRoute.map { ["chat": $0] } ?? [:], uniquingKeysWith: { first, _ in first }) {
            guard Self.stringFrom(parsedSurfaceModels, key: surface) == nil, let saved = unavailable[route] else { continue }
            unusablePicks[surface] = "\(saved) isn't offered on \(Self.displayName(for: route)), so an available model must be chosen in Providers."
        }
        return RoutingSnapshotInputs(
            saved: (parsedSurfaceModels, parsedSurfaceEfforts, parsedSurfaceServiceTiers, routesBeforeRetirement),
            effective: (surfaceModels, surfaceEfforts, surfaceServiceTiers, activeProviders),
            catalogs: (accountCatalogs, openRouterCatalog, catalogFaults),
            retiredPickSurfaces: retiredPickSurfaces, unusablePicks: unusablePicks, chatRoute: chatRoute,
            savedDefaults: savedDefaults
        )
    }

    private struct CanonicalTuple: Equatable {
        let model: String
        let effort: String
        let serviceTier: String
        let provider: String?
    }

    private typealias RoutingGroups = (
        chatTuple: CanonicalTuple, retiredOverrideSurfaces: Set<String>,
        canonicalByGroup: [String: CanonicalTuple], inconsistentGroups: [String: String]
    )

    private func resolveRoutingGroups(_ inputs: RoutingSnapshotInputs) -> RoutingGroups {
        let (parsedSurfaceModels, parsedSurfaceEfforts, parsedSurfaceServiceTiers, routesBeforeRetirement) = inputs.saved
        let (surfaceModels, surfaceEfforts, surfaceServiceTiers, _) = inputs.effective
        let (accountCatalogs, openRouterCatalog, _) = inputs.catalogs
        let retiredPickSurfaces = inputs.retiredPickSurfaces
        let unusablePicks = inputs.unusablePicks
        let chatRoute = inputs.chatRoute
        let savedDefaults = inputs.savedDefaults
        let chatModelRaw = Self.stringFrom(surfaceModels, key: "chat")
            ?? (unusablePicks["chat"] != nil
                ? nil
                : chatRoute.flatMap { savedDefaults[$0] })
            ?? ""
        let chatModel = Self.normalizeModelIdStatic(chatModelRaw)
        let chatEffortRaw = Self.stringFrom(surfaceEfforts, key: "chat")
            ?? (chatRoute == "openrouter" ? openRouterCatalog?.first { $0.id == chatModel }?.default_reasoning_effort : nil)
            ?? accountCatalogs[chatRoute ?? ""]?.first { $0.id == chatModel }?.defaultReasoningEffort
            ?? (chatRoute == "moonshot" ? MoonshotModelCatalog.defaultReasoningEffort(for: chatModel) : nil)
            ?? chatRoute.flatMap { FirstPartyModelCatalog.descriptor(for: chatModel, providerID: $0, dataRoot: dataRoot)?.defaultReasoningEffort }
            ?? ""
        let chatEffort = TextNormalization.trimmedLowercased(chatEffortRaw)
        let chatServiceTier = TextNormalization.trimmedLowercased(
            Self.stringFrom(surfaceServiceTiers, key: "chat") ?? "default"
        )
        let chatTuple = CanonicalTuple(
            model: chatModel,
            effort: chatEffort,
            serviceTier: chatServiceTier,
            provider: chatRoute
        )
        func tuple(
            for surface: String,
            models: JSONValue,
            efforts: JSONValue,
            tiers: JSONValue,
            routes: [String: String], base: CanonicalTuple
        ) -> CanonicalTuple? {
            let saved = Self.stringFrom(models, key: surface)
            guard saved != nil || routes[surface] != nil
                || Self.stringFrom(efforts, key: surface) != nil
                || Self.stringFrom(tiers, key: surface) != nil else { return nil }
            let provider = routes[surface] ?? base.provider
            let model = Self.normalizeModelIdStatic(
                saved ?? (routes[surface] == nil ? base.model : provider.flatMap { savedDefaults[$0] } ?? "")
            )
            return CanonicalTuple(
                model: model,
                effort: TextNormalization.trimmedLowercased(Self.stringFrom(efforts, key: surface) ?? base.effort),
                serviceTier: TextNormalization.trimmedLowercased(
                    Self.stringFrom(tiers, key: surface) ?? base.serviceTier
                ),
                provider: provider
            )
        }
        var retiredOverrideSurfaces: Set<String> = []
        var canonicalByGroup: [String: CanonicalTuple] = [:]
        var inconsistentGroups: [String: String] = [:]
        for group in ProviderSurfaceGroups.routing {
            if group.id == ProviderSurfaceGroups.chat.id {
                canonicalByGroup[group.id] = chatTuple
                continue
            }
            guard let lead = group.surfaces.first else { continue }
            let parent = ProviderSurfaceGroups.parent(of: lead)
            if let fault = inconsistentGroups[parent.id], routesBeforeRetirement[lead] == nil {
                inconsistentGroups[group.id] = fault
                continue
            }
            let base = canonicalByGroup[parent.id] ?? chatTuple
            let members = group.surfaces.map {
                tuple(for: $0, models: parsedSurfaceModels, efforts: parsedSurfaceEfforts,
                      tiers: parsedSurfaceServiceTiers, routes: routesBeforeRetirement, base: base)
            }
            if members.allSatisfy({ $0 == nil }) {
                canonicalByGroup[group.id] = base
                if parent.surfaces.contains(where: retiredOverrideSurfaces.contains) {
                    retiredOverrideSurfaces.formUnion(group.surfaces)
                }
            } else if let first = members.first ?? nil, members.allSatisfy({ $0 == first }) {
                canonicalByGroup[group.id] = first
                if group.surfaces.contains(where: retiredPickSurfaces.contains) {
                    retiredOverrideSurfaces.formUnion(group.surfaces)
                }
            } else {
                let savedKeys = zip(group.surfaces, members).filter { $0.1 != nil }.map { $0.0 }
                inconsistentGroups[group.id] = """
                    \(group.title) has partial or conflicting saved choices at \(savedKeys.joined(separator: ", ")). Choose one complete group choice or \
                    turn Same as Chat on in Providers.
                    """
            }
        }
        return (chatTuple, retiredOverrideSurfaces, canonicalByGroup, inconsistentGroups)
    }

    private func resolveSurfaceRoutes(
        _ inputs: RoutingSnapshotInputs, groups: RoutingGroups, revision: Double, telegramPinDiffers: Bool
    ) -> ProviderRoutingSnapshot {
        let (surfaceModels, _, _, activeProviders) = inputs.effective
        let (accountCatalogs, openRouterCatalog, catalogFaults) = inputs.catalogs
        let (chatTuple, retiredOverrideSurfaces, canonicalByGroup, inconsistentGroups) = groups
        let chatRoute = inputs.chatRoute
        let savedDefaults = inputs.savedDefaults
        var unusablePicks = inputs.unusablePicks
        func supportedEfforts(model: String, route: String?) -> [String]? {
            if Self.normalizeProviderId(route ?? "") == "openrouter" {
                return openRouterCatalog?.first { $0.id == model }?.supported_reasoning_efforts
            }
            if Self.normalizeProviderId(route ?? "") == "moonshot" {
                return MoonshotModelCatalog.supportedReasoningEfforts(for: model)
            }
            return accountCatalogs[route ?? ""]?.first { $0.id == model }?.supportedReasoningEfforts
                ?? FirstPartyModelCatalog.routeSupportedEfforts(model, providerID: route ?? "", dataRoot: dataRoot)
        }
        var out: [String: SurfacePreference] = [:]
        var resolvedProviders: [String: String] = [:]
        var mismatchedPicks: [String: String] = [:]
        for surface in MODEL_SURFACES {
            if let group = ProviderSurfaceGroups.group(for: surface), let fault = inconsistentGroups[group.id] {
                unusablePicks[surface] = fault
                out[surface] = SurfacePreference(surface: surface, model: "", reasoningEffort: "")
                continue
            }
            let canonical = ProviderSurfaceGroups.group(for: surface)
                .flatMap { canonicalByGroup[$0.id] } ?? chatTuple
            let route = canonical.provider ?? activeProviders[surface]
            let unusableBlocksFallback = retiredOverrideSurfaces.contains(surface)
                || (canonical.provider == chatRoute && unusablePicks["chat"] != nil)
            let model = canonical.model.isEmpty
                ? (unusableBlocksFallback
                    ? ""
                    : Self.normalizeModelIdStatic(
                        route.flatMap { savedDefaults[$0] } ?? ""
                    ))
                : canonical.model
            var effectiveModel = retiredOverrideSurfaces.contains(surface) ? "" : model
            if route == "deepseek" { effectiveModel = FirstPartyModelCatalog.deepSeekModelID(effectiveModel) }
            if !effectiveModel.isEmpty, let route,
               let family = inferProviderForModel(model),
               !Self.providerCanServeModel(route, inferredProvider: family) {
                mismatchedPicks[surface] = "\(model) isn't available on \(route). Choose one."
                effectiveModel = ""
            }
            if !effectiveModel.isEmpty, let route,
               let listed = FirstPartyModelCatalog.listedSpelling(effectiveModel, providerID: route, dataRoot: dataRoot) {
                effectiveModel = listed
            }
            var effort = canonical.effort
            do {
                if !effectiveModel.isEmpty, let route, let fault = catalogFaults[route] {
                    throw ProviderRoutingError.configurationFailed(fault)
                }
                effort = try Self.normalizeReasoningEffortStatic(
                    canonical.effort, model: effectiveModel, providerID: route,
                    supportedReasoningEfforts: supportedEfforts(model: effectiveModel, route: route)
                )
                guard SERVICE_TIER_OPTIONS.contains(canonical.serviceTier) else {
                    throw ProviderRoutingError.configurationFailed(
                        "Saved service tier '\(canonical.serviceTier)' is invalid. Choose Default or Fast in Providers.")
                }
                if canonical.serviceTier == "priority", !effectiveModel.isEmpty, let route {
                    let supportsFast = accountCatalogs[route]?.first { $0.id == effectiveModel }?.supportsFast
                        ?? FirstPartyModelCatalog.descriptor(for: effectiveModel, providerID: route, dataRoot: dataRoot)?.supportsFast
                    guard supportsFast == true else {
                        throw ProviderRoutingError.configurationFailed(
                            "Fast is unsupported or unknown for \(effectiveModel) on \(route). Choose a supported tier in Providers.")
                    }
                }
            } catch {
                unusablePicks[surface] = error.localizedDescription
                effectiveModel = ""
            }
            if let route, !route.isEmpty { resolvedProviders[surface] = route }
            out[surface] = SurfacePreference(
                surface: surface,
                model: effectiveModel,
                reasoningEffort: effort,
                serviceTier: canonical.serviceTier
            )
        }
        var pinnedModels: [String: String] = [:]
        if case .object(let models) = surfaceModels {
            for (surface, value) in models {
                guard case .string(let model) = value, !model.isEmpty else { continue }
                pinnedModels[surface] = model
            }
        }
        unusablePicks["telegram"] = unusablePicks["chat"]
        return ProviderRoutingSnapshot(
            preferences: out,
            activeProviders: resolvedProviders,
            pinnedModels: pinnedModels,
            pinnedProviders: inputs.saved.routes,
            telegramPinDiffers: telegramPinDiffers ? true : nil,
            unusablePicks: unusablePicks.merging(mismatchedPicks) { saved, _ in saved },
            revision: revision
        )
    }
    public func modelForSurface() async throws -> SurfacePreference {
        let prefs = try await computeModelPreferences()
        guard let preference = prefs["chat"] else {
            throw ProviderRoutingError.configurationFailed("No resolved model preference for chat.")
        }
        return preference
    }
    public func chatRouteProvider() async throws -> String? {
        ProviderRoutingSurfaceLookup.value(try await checkedRoutingSnapshot().activeProviders, "chat")
    }
    public nonisolated func inferProviderForModel(_ modelId: String) -> String? {
        Self.inferredProviderID(forModel: modelId, dataRoot: dataRoot)
    }
    nonisolated func catalogRows(_ providerID: String, preview: Bool = false)
        -> (rows: [ProviderModelInfo], fault: String?) {
        if providerID == "openrouter" || providerID == "moonshot" {
            let openRouter = providerID == "openrouter"
            let cache = openRouter ? OpenRouterModelCatalog.cache : MoonshotModelCatalog.cache
            do {
                guard let catalog = try cache.currentCache(dataRoot: dataRoot) else {
                    let name = openRouter ? "OpenRouter" : "Moonshot"
                    return ([], "\(name) model catalog is not available. Refresh its models in Providers.")
                }
                return (catalog.models, nil)
            } catch { return ([], error.localizedDescription) }
        }
        if providerID == "codex" || providerID == "openai_oauth_direct" {
            let account = CodexAccountModelCatalog(dataRoot: dataRoot, preview: preview)
            return (account.providerModels(providerID: providerID), account.fault)
        }
        if FirstPartyModelDiscovery.isLiveRoute(providerID) {
            let list = FirstPartyModelDiscovery.currentList(route: providerID, dataRoot: dataRoot)
            return (list.models.map { list.modelInfo($0, route: providerID) }, nil)
        }
        guard providerID == TextNormalization.trimmedLowercased(providerID) else { return ([], nil) }
        return (FirstPartyModelCatalog.models(forProviderID: providerID).map(\.providerModelInfo), nil)
    }
    public nonisolated func checkedCatalogModels(for providerID: String, preview: Bool = false) throws -> [ProviderModelInfo] {
        let catalog = catalogRows(providerID, preview: preview)
        if let fault = catalog.fault { throw ProviderRoutingError.configurationFailed(fault) }
        guard !catalog.rows.isEmpty else {
            throw ProviderRoutingError.configurationFailed("\(providerID)'s model catalog is unavailable. Refresh its models in Providers.")
        }
        return catalog.rows
    }

    public nonisolated static func inferredProviderID(forModel modelId: String, dataRoot: URL? = nil) -> String? {
        let lower = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return nil }
        if lower.contains("/") { return "openrouter" }
        if lower.hasPrefix("claude") { return "anthropic_oauth_direct" }
        if lower.hasPrefix("gpt") { return "openai_oauth_direct" }
        if lower.hasPrefix("grok") { return "xai_oauth_direct" }
        if lower.hasPrefix("gemini-") { return "google" }
        if lower.hasPrefix("deepseek-") { return "deepseek" }
        if FirstPartyModelCatalog.shippedDescriptor(for: lower, providerID: "amazon_bedrock") != nil { return "amazon_bedrock" }
        if FirstPartyModelCatalog.kimiCodeModelIDSet.contains(lower) { return "kimi-code" }
        let metaRow = if let dataRoot { FirstPartyModelCatalog.descriptor(for: lower, providerID: "meta", dataRoot: dataRoot) }
            else { FirstPartyModelCatalog.shippedDescriptor(for: lower, providerID: "meta") }
        if metaRow != nil { return "meta" }
        if FirstPartyModelCatalog.shippedDescriptor(for: lower, providerID: "moonshot") != nil
            || dataRoot.map({ MoonshotModelCatalog.isKnownCatalogModelID(lower, dataRoot: $0) }) == true {
            return "moonshot"
        }
        return nil
    }
    private nonisolated func configuredDefaultModel(_ providerId: String, cache: ProviderConfigCache?) -> String? {
        let id = providerId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !id.contains("/") else { return nil }
        let read = cache?.reads[id] ?? readProviderConfig(id)
        if let reason = read.unreadable {
            FileHandle.standardError.write(Data("[provider-routing] keeping the current model: \(reason)\n".utf8))
            return nil
        }
        return (read.object?["default_model"] as? String).trimmedNonEmpty
    }
    nonisolated static func providerCanServeModel(
        _ activeProvider: String,
        inferredProvider: String
    ) -> Bool {
        let active = normalizeProviderId(activeProvider)
        let inferred = normalizeProviderId(inferredProvider)
        return active == inferred || (active == "codex" && inferred == "openai")
    }
}

public func verifiedContextLength(
    forModel modelId: String,
    providerID: String?,
    dataRoot: URL? = nil
) -> Int? {
    guard let model = modelId.trimmedNonEmpty else { return nil }
    guard let provider = providerID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
          !provider.isEmpty else { return nil }
    guard provider == "openrouter" || CodexAccountModelCatalog.isAccountBackedProvider(provider)
        || FirstPartyModelCatalog.hasCatalog(provider) else { return nil }
    let root = dataRoot ?? PersistenceCore.defaultDataRoot()
    let rows = ProviderRouter(dataRoot: root).catalogRows(provider).rows
    let listed = FirstPartyModelCatalog.listedSpelling(model, providerID: provider, dataRoot: root) ?? model
    let row = ProviderRouter.listed(listed, provider: provider, in: rows)
    guard let length = row?.context_length, length > 0 else { return nil }
    return length
}
