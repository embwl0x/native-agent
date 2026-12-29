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
        revision: Double = 0, catalogs: Catalogs
    ) throws -> ProviderRoutingSnapshot {
        var choices = surfaces, accounts = activeProviders
        let pin = choices.removeValue(forKey: "telegram")?.objectValue
        let account = accounts.removeValue(forKey: "telegram")
        let inputs = prepareRoutingSnapshot(
            surfaces: choices, activeProviders: accounts, soleConnectedRoute: soleConnectedRoute,
            configCache: configCache, catalogs: catalogs
        )
        let groups = resolveRoutingGroups(inputs)
        let chat = groups.chatTuple
        let model = pin?["model"]?.stringValue.trimmedNonEmpty ?? chat.model
        let effort = pin?["reasoningEffort"]?.stringValue.trimmedNonEmpty?.lowercased() ?? chat.effort
        let tier = pin?["serviceTier"]?.stringValue.trimmedNonEmpty?.lowercased() ?? chat.serviceTier
        let previous = CanonicalTuple(model: model, effort: effort, serviceTier: tier, provider: account ?? chat.provider)
        return resolveSurfaceRoutes(inputs, groups: groups, revision: revision, telegramPinDiffers: previous != chat)
    }

    private struct RoutingSnapshotInputs {
        let saved: (models: JSONValue, efforts: JSONValue, tiers: JSONValue, routes: [String: String])
        let effective: (models: JSONValue, efforts: JSONValue, tiers: JSONValue, routes: [String: String])
        let catalogs: Catalogs
        let retiredPickSurfaces: Set<String>
        let unusablePicks: [String: String]
        let chatRoute: String?
        let savedDefaults: [String: String]
    }

    private func prepareRoutingSnapshot(
        surfaces: [String: JSONValue], activeProviders: [String: String], soleConnectedRoute: String?,
        configCache: ProviderConfigCache?, catalogs: Catalogs
    ) -> RoutingSnapshotInputs {
        let surfacesFile = JSONValue.object(surfaces)
        let (parsedSurfaceModels, parsedSurfaceEfforts, parsedSurfaceServiceTiers) = Self.parseSurfacesFile(surfacesFile)
        var retiredPickSurfaces = Set<String>()
        for (surface, value) in parsedSurfaceModels.objectValue ?? [:] {
            guard let model = value.trimmedString,
                  let route = ProviderSurfaceGroups.savedProvider(for: surface, in: activeProviders)
                    ?? Self.inferredProviderID(forModel: model, catalogs: catalogs),
                  route != "openrouter" else { continue }
            let catalog = catalogs[route]
            if catalog.canRetirePick, catalog.row(model) == nil { retiredPickSurfaces.insert(surface) }
        }
        var unusablePicks: [String: String] = [:]
        if case .object(let parsed) = parsedSurfaceModels {
            for surface in retiredPickSurfaces {
                guard case .string(let unusable)? = parsed[surface] else { continue }
                let route = ProviderSurfaceGroups.savedProvider(for: surface, in: activeProviders)
                if let route, catalogs[route].list?.unrunnable.contains(where: { FirstPartyModelDiscovery.sameModel($0, unusable) }) == true {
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
            let catalog = catalogs[route]
            let missing = route != "openrouter" && !catalog.rows.isEmpty && catalog.row(saved) == nil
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
            catalogs: catalogs,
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
            ?? chatRoute.flatMap { inputs.catalogs[$0].row(chatModel)?.default_reasoning_effort }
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
        let catalogs = inputs.catalogs
        let (chatTuple, retiredOverrideSurfaces, canonicalByGroup, inconsistentGroups) = groups
        let chatRoute = inputs.chatRoute
        let savedDefaults = inputs.savedDefaults
        var unusablePicks = inputs.unusablePicks
        var issues: [String: ProviderRoutingSnapshot.CatalogIssue] = [:]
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
            if retiredOverrideSurfaces.contains(surface) || inputs.retiredPickSurfaces.contains(surface) {
                issues[surface] = .missing
            }
            var effectiveModel = retiredOverrideSurfaces.contains(surface) ? "" : model
            if route == "deepseek" { effectiveModel = FirstPartyModelCatalog.deepSeekModelID(effectiveModel) }
            if !effectiveModel.isEmpty, let route, route != "openrouter",
               let family = Self.inferredProviderID(forModel: model, catalogs: catalogs),
               !Self.providerCanServeModel(route, inferredProvider: family) {
                mismatchedPicks[surface] = "\(model) isn't available on \(route). Choose one."
                effectiveModel = ""
            }
            let catalog = route.map { catalogs[$0] }
            var effort = canonical.effort
            do {
                let row: ProviderModelInfo?
                if !effectiveModel.isEmpty, let catalog, route == "openrouter" {
                    switch catalog.lookup(effectiveModel) {
                    case .available(let found): row = found
                    case .unknown(let note):
                        issues[surface] = .unverified
                        unusablePicks[surface] = note
                        row = nil
                    case .unavailable:
                        issues[surface] = .missing
                        unusablePicks[surface] = "\(effectiveModel) isn't offered on OpenRouter, so an available model must be chosen in Providers."
                        effectiveModel = ""
                        row = nil
                    }
                } else if !effectiveModel.isEmpty, let catalog, let fault = catalog.fault {
                    issues[surface] = .unverified
                    throw ProviderRoutingError.configurationFailed(fault)
                } else {
                    row = catalog?.row(effectiveModel)
                    if catalog?.list?.isLive == true, let row { effectiveModel = row.id }
                }
                if issues[surface] != .unverified {
                    effort = try Self.normalizeReasoningEffortStatic(
                        canonical.effort, model: effectiveModel, providerID: route,
                        supportedReasoningEfforts: row?.supported_reasoning_efforts
                    )
                    guard SERVICE_TIER_OPTIONS.contains(canonical.serviceTier) else {
                        throw ProviderRoutingError.configurationFailed(
                            "Saved service tier '\(canonical.serviceTier)' is invalid. Choose Default or Fast in Providers.")
                    }
                    if canonical.serviceTier == "priority", !effectiveModel.isEmpty, let route {
                        guard row?.supports_fast == true else {
                            throw ProviderRoutingError.configurationFailed(
                                "Fast is unsupported or unknown for \(effectiveModel) on \(route). Choose a supported tier in Providers.")
                        }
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
        var snapshot = ProviderRoutingSnapshot(
            preferences: out,
            activeProviders: resolvedProviders,
            pinnedModels: pinnedModels,
            pinnedProviders: inputs.saved.routes,
            telegramPinDiffers: telegramPinDiffers ? true : nil,
            unusablePicks: unusablePicks.merging(mismatchedPicks) { saved, _ in saved },
            revision: revision
        )
        issues["telegram"] = issues["chat"]
        snapshot.catalogIssues = issues
        return snapshot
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
    public nonisolated static func inferredProviderID(forModel modelId: String, dataRoot: URL? = nil) -> String? {
        inferredProviderID(forModel: modelId, catalogs: dataRoot.map { Catalogs($0) })
    }
    private nonisolated static func inferredProviderID(forModel modelId: String, catalogs: Catalogs?) -> String? {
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
        if FirstPartyModelCatalog.shippedDescriptor(for: lower, providerID: "meta") != nil
            || catalogs?["meta"].row(lower) != nil { return "meta" }
        if FirstPartyModelCatalog.shippedDescriptor(for: lower, providerID: "moonshot") != nil
            || catalogs?["moonshot"].row(lower) != nil {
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
    let row = ProviderRouter(dataRoot: root).catalogRows(provider).row(model)
    guard let length = row?.context_length, length > 0 else { return nil }
    return length
}
