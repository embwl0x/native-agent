import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `ProviderRouter+Selection.swift` | ProviderRouter picker inventory, selection writes and projection settlement |
extension ProviderRouter {
    public func listProviders() async throws -> [Provider] {
        try await checkedProviderSnapshot().providers
    }
    public func checkedProviderSnapshot(
        authEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> ProviderCatalogSnapshot {
        async let openRouterRead = OpenRouterModelCatalog.modelsWithFreshness(dataRoot: dataRoot)
        async let moonshotRead = MoonshotModelCatalog.modelsWithFreshness(dataRoot: dataRoot)
        let (openRouter, moonshot) = await (openRouterRead, moonshotRead)
        let state = try await reconciledPickerState()
        let inventory = try nativeListProviders(
            openRouterModels: openRouter.models.map { $0.providerJSON() },
            moonshotModels: moonshot.models.map { $0.providerJSON() },
            authEnvironment: authEnvironment,
            additionalProviderIDs: Set(state.active.values),
            savedModels: Set(state.surfaces.values.compactMap { $0.objectValue?["model"]?.stringValue })
        )
        let cache = inventory.cache
        return ProviderCatalogSnapshot(
            routing: try routingSnapshot(
                surfaces: state.surfaces, activeProviders: state.active,
                soleConnectedRoute: soleConnectedProviderID(cache: cache), configCache: cache,
                revision: state.revision
            ),
            providers: inventory.providers.map { provider in
                var row = provider
                if case .object(var extras)? = row.extras {
                    if row.id == "openrouter" { extras["models_note"] = openRouter.note.map(JSONValue.string) }
                    if row.id == "moonshot" { extras["models_note"] = moonshot.note.map(JSONValue.string) }
                    row.extras = .object(extras)
                }
                return row
            },
            rowSet: ProviderSurfaceRowSet(
                surfacePreferenceKeys: Set(state.surfaces.keys), activeProviderKeys: Set(state.active.keys)
            )
        )
    }
    nonisolated func savedModelInSlot(_ surface: String, route: String, surfaces: [String: JSONValue], active: [String: String],
                                      soleConnectedRoute: String?) -> String? {
        let models = Self.parseSurfacesFile(.object(surfaces)).0
        let ownRoute = active[surface]
        guard (ownRoute ?? active["chat"] ?? soleConnectedRoute) == route else { return nil }
        if let model = Self.stringFrom(models, key: surface) { return model }
        if ownRoute == nil, let model = Self.stringFrom(models, key: "chat") { return model }
        let saved = (readProviderConfig(route).object?["default_model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return saved?.isEmpty == false ? saved : nil
    }
    public func selectionValidator(reasoningEffort: String? = nil) async throws -> @Sendable (String, String, String?) throws -> Void {
        let providers = try await checkedProviderSnapshot().providers
        let dataRoot = self.dataRoot
        return { route, model, savedInSlot in
            guard let provider = providers.first(where: { $0.id == route }),
                  provider.configured == true,
                  case .array(let models)? = provider.modelCatalog,
                  let row = FirstPartyModelCatalog.pickerRow(model, providerID: route, rows: models, dataRoot: dataRoot) else {
                throw ProviderRoutingError.configurationFailed("\(route) cannot serve \(model). Refresh Providers and choose an available model.")
            }
            guard ModelSlot.mayHold(model, rowOffered: row["offered"] != .bool(false), savedInSlot: savedInSlot) else {
                var note: String?
                if case .object(let extras)? = provider.extras { note = extras["models_note"]?.stringValue }
                throw ProviderRoutingError.configurationFailed(
                    ModelSlot.refusal(note: note, accountName: ProviderRouter.displayName(for: route)))
            }
            guard case .array(let efforts)? = row["supported_reasoning_efforts"] else {
                throw ProviderRoutingError.configurationFailed("\(route)'s thinking capabilities for \(model) are unavailable. Reload Providers.")
            }
            if let reasoningEffort, !efforts.isEmpty, !efforts.contains(.string(reasoningEffort)) {
                throw ProviderRoutingError.configurationFailed("\(model) does not offer Think \(reasoningEffort). Choose a declared level in Providers.")
            }
        }
    }
    public func getProvider(id: String) async throws -> Provider {
        guard let provider = try await listProviders().first(where: { $0.id == id }) else {
            throw ProviderRoutingError.providerNotFound
        }
        return provider
    }
    public struct BotModelRefusal: Sendable, Equatable {
        public let field: String?
        public let code: String
        public let message: String
    }
    public func botModelRefusal(provider: String, model: String, held: String?) throws -> BotModelRefusal? {
        let openRouterModels = OpenRouterModelCatalog.cache.currentModels(dataRoot: dataRoot)?.map { $0.providerJSON() }
        let moonshotModels = MoonshotModelCatalog.cache.currentModels(dataRoot: dataRoot)?.map { $0.providerJSON() }
        let route = provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let notConnected = "\(provider) is not connected. Connect it in Providers, or choose an account that is."
        guard let account = try nativeListProviders(openRouterModels: openRouterModels, moonshotModels: moonshotModels).providers
                .first(where: { $0.configured == true && $0.id.lowercased() == route }) else {
            return .init(field: "provider", code: "provider_not_connected", message: notConnected)
        }
        let readiness = providerReadiness(id: account.id)
        guard readiness.ready else {
            return .init(field: "provider", code: "provider_not_connected",
                         message: readiness.detail.isEmpty ? notConnected : "\(notConnected) \(readiness.detail)")
        }
        if let fault = catalogRows(account.id).fault {
            return .init(field: nil, code: "model_catalog_unavailable", message: fault)
        }
        guard case .array(let rows)? = account.modelCatalog,
              let row = FirstPartyModelCatalog.pickerRow(model, providerID: account.id, rows: rows, dataRoot: dataRoot) else {
            return .init(field: "model", code: "model_not_offered",
                         message: "\(provider) does not list \(model). Pick a model from bot.list include_models true.")
        }
        guard ModelSlot.mayHold(model, rowOffered: row["offered"] != .bool(false), savedInSlot: held) else {
            var note: String?
            if case .object(let extras)? = account.extras { note = extras["models_note"]?.stringValue }
            return .init(field: "model", code: "model_not_offered",
                         message: ModelSlot.refusal(note: note, accountName: Self.displayName(for: account.id)))
        }
        return nil
    }
    public func botModelChoices() throws -> JSONValue {
        let openRouterModels = OpenRouterModelCatalog.cache.currentModels(dataRoot: dataRoot)?.map { $0.providerJSON() }
        let moonshotModels = MoonshotModelCatalog.cache.currentModels(dataRoot: dataRoot)?.map { $0.providerJSON() }
        let rows = try nativeListProviders(
            openRouterModels: openRouterModels, moonshotModels: moonshotModels
        ).providers.filter { $0.configured == true }.map { provider in
            let live = FirstPartyModelDiscovery.isLiveRoute(provider.id)
            let shipped = !live && !CodexAccountModelCatalog.isAccountBackedProvider(provider.id)
                && (provider.id != "moonshot" || moonshotModels == nil)
                && !FirstPartyModelCatalog.models(forProviderID: provider.id).isEmpty
            let models: [[String: JSONValue]]
            if case .array(let saved)? = provider.modelCatalog {
                models = saved.compactMap { if case .object(let row) = $0, row["offered"] != .bool(false) { return row }; return nil }
            } else { models = [] }
            let keys: Set<String> = ["id", "name", "supported_reasoning_efforts", "default_reasoning_effort", "supports_fast", "supports_tools",
                "controls_note"]
            var choice: [String: JSONValue] = [
                "provider": .string(provider.id), "name": .string(provider.displayName ?? provider.id),
                "readiness": .string("credentials_available"),
                "catalog_source": .string(shipped ? "shipped_catalog" : "local_catalog_suggestions"),
                "models": .array(models.prefix(40).map { .object($0.filter { keys.contains($0.key) }) }),
                "models_truncated": .bool(models.count > 40)
            ]
            if live {
                let isProviderList = FirstPartyModelDiscovery.currentList(route: provider.id, dataRoot: dataRoot).isLive
                choice["catalog_source"] = .string(isProviderList ? "provider_list" : "shipped_floor")
            } else if models.isEmpty {
                choice["catalog_source"] = .string("unavailable")
            }
            if case .object(let extras)? = provider.extras, let note = extras["models_note"] {
                choice["models_note"] = note
            }
            return JSONValue.object(choice)
        }
        return .object(["providers": .array(rows),
            "detail": .string("""
                Choose provider, model and reasoning_effort explicitly. These are local catalog choices on configured accounts, not a live service test. \
                Non-shipped catalogs may be incomplete; creation validates the chosen route. No account or model setting changed.
                """)])
    }
    public func configureProvider(id: String, config: JSONValue, expectedRevision: String? = nil) async throws {
        guard case .object(let body) = config else {
            throw ProviderRoutingError.invalidRequest
        }
        guard !id.isEmpty, id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || "_-".unicodeScalars.contains($0) }) else {
            throw ProviderRoutingError.invalidRequest
        }
        try Self.validateProviderConfiguration(body)
        try ProviderStateValidation.credentialFields(body)
        let path = providersDir.appendingPathComponent("\(id).json")
        try FileManager.default.createDirectory(at: providersDir, withIntermediateDirectories: true)
        try await DurableFiles.withFileLock(path) {
            let current = try id == "xai_oauth_direct"
                ? XAIOAuthCredentialStore.metadata(at: path)
                : ProviderStateValidation.dataIfPresent(at: path)
            if let expectedRevision, Self.providerConfigurationRevision(current) != expectedRevision {
                throw WireFailure(code: "provider_conflict", message: "This account changed while editing. Read the account and apply the edit again.",
                    cause: nil, effects: .none)
            }
            if id == "xai_oauth_direct" { _ = try XAIOAuthCredentialStore.read(at: path) }
            var entry = try Self.loadProviderStateObjectChecked(
                at: path,
                description: "provider \(id) configuration"
            )
            try Self.validateProviderConfiguration(entry)
            try ProviderStateValidation.credentialFields(entry)
            if let mode = JSONValue.firstTrimmedString(body, keys: ["auth_mode"]) {
                entry["auth_mode"] = .string(mode)
            }
            let oldReference = JSONValue.firstTrimmedString(entry, keys: [ProviderAPIKeyStore.referenceField])
            var newReference: String?
            if let apiKey = JSONValue.firstTrimmedString(body, keys: ["api_key"]) {
                let reference = try ProviderAPIKeyStore.insert(apiKey)
                newReference = reference
                entry[ProviderAPIKeyStore.referenceField] = .string(reference)
                entry.removeValue(forKey: "api_key")
            }
            if let accessToken = JSONValue.firstTrimmedString(body, keys: ["access_token"]) {
                for key in ["tokens", "refresh_token", "id_token", "account_id", "account", "user_info",
                            "oauth_account_identity", "refresh_token_account_identity", "expires_at", "expires_in"] {
                    entry.removeValue(forKey: key)
                }
                entry["access_token"] = .string(accessToken)
            }
            if let model = JSONValue.firstTrimmedString(body, keys: ["default_model"]) {
                entry["default_model"] = .string(model)
            }
            if entry["auth_mode"] == nil, body.keys.contains(where: { $0 != "default_model" }) {
                entry["auth_mode"] = .string(id.contains("oauth") ? "oauth" : "api_key")
            }
            do {
                if id == "xai_oauth_direct", entry["access_token"] != nil {
                    let object = try ProviderStateValidation.credential(data: JSONEncoder().encode(JSONValue.object(entry)))
                    try XAIOAuthCredentialStore.write(object, to: path)
                } else {
                    try await DurableFiles.writeJSON(.object(entry), to: path)
                }
            } catch {
                if let newReference {
                    var unreferenced = false
                    do {
                        let saved = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: path))
                        if case .object(let object) = saved {
                            unreferenced = JSONValue.firstTrimmedString(object, keys: [ProviderAPIKeyStore.referenceField]) != newReference
                        }
                    } catch {
                        let failure = error as NSError
                        unreferenced = failure.domain == NSCocoaErrorDomain
                            && failure.code == NSFileReadNoSuchFileError
                    }
                    if unreferenced {
                        do {
                            try ProviderAPIKeyStore.delete(newReference)
                        } catch {
                            nativeLog("provider_credentials: save failed; unused Keychain item cleanup failed")
                        }
                    }
                }
                throw error
            }
            if newReference != nil, let oldReference {
                do {
                    try ProviderAPIKeyStore.delete(oldReference)
                } catch {
                    nativeLog("provider_credentials: key saved; unused Keychain item cleanup failed")
                }
            }
        }
        Task { [dataRoot] in
            switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "moonshot":
                _ = await MoonshotModelCatalog.modelsWithFreshness(dataRoot: dataRoot, refresh: true)
            case "openrouter":
                _ = await OpenRouterModelCatalog.modelsWithFreshness(dataRoot: dataRoot, refresh: true)
            default:
                break
            }
        }
    }
    public func saveModelConfig(_ body: JSONValue) async throws {
        guard case .object(let obj) = body,
              let rawSurface = JSONValue.firstTrimmedString(obj, keys: ["surface"]) else {
            throw ProviderRoutingError.invalidRequest
        }
        let surface = canonicalRoutingSurface(rawSurface)
        guard MODEL_SURFACES.contains(surface) else {
            throw ProviderRoutingError.invalidRequest
        }
        let model = JSONValue.firstTrimmedString(obj, keys: ["model"])
        let effort = JSONValue.firstTrimmedString(obj, keys: ["reasoningEffort"])
        let serviceTier = JSONValue.firstTrimmedString(obj, keys: ["serviceTier"])
        try await saveSurfaceConfiguration(
            surface: surface,
            model: model,
            reasoningEffort: effort,
            serviceTier: serviceTier
        )
    }
    public func saveGroupSelection(
        group: ProviderSurfaceGroup,
        providerID: String? = nil,
        model: String? = nil,
        reasoningEffort: String? = nil,
        serviceTier: String? = nil,
        clearOverride: Bool = false,
        explicitControls: Bool = false,
        expectedRevision: Double? = nil,
        expectedChatChoice: ProviderTurnChoice? = nil
    ) async throws -> ProviderGroupWriteResult {
        guard ProviderSurfaceGroups.all.contains(group)
            || (group.surfaces.count == 1 && MODEL_SURFACES.contains(group.surfaces[0])) else {
            throw ProviderRoutingError.invalidRequest
        }
        let surfaces = group.surfaces.filter { !clearOverride || $0 != "chat" }
        var reasoningEffort = reasoningEffort, serviceTier = serviceTier
        if let model, !clearOverride {
            (reasoningEffort, serviceTier) = try await controls(reasoningEffort, serviceTier, carriedTo: model,
                providerID: providerID, surface: surfaces.first ?? "chat", explicit: explicitControls)
        }
        return try await saveSurfaceConfigurations(
            surfaces: surfaces, model: model, reasoningEffort: reasoningEffort,
            serviceTier: serviceTier, providerId: providerID,
            seedMissingControls: model != nil || providerID != nil,
            reconcilePinnedModelWithProvider: model == nil && !clearOverride,
            clearOverride: clearOverride,
            expectedRevision: expectedRevision, expectedChatChoice: expectedChatChoice
        )
    }
    private func controls(_ reasoningEffort: String?, _ serviceTier: String?, carriedTo model: String, providerID: String?,
                          surface: String, explicit: Bool) async throws -> (String?, String?) {
        let snapshot = try await checkedProviderSnapshot()
        guard let route = providerID ?? snapshot.routing.activeProviders[surface],
              let provider = snapshot.providers.first(where: { $0.id == route }),
              case .array(let models)? = provider.modelCatalog,
              let row = FirstPartyModelCatalog.pickerRow(model, providerID: route, rows: models, dataRoot: dataRoot) else {
            return (reasoningEffort, serviceTier)
        }
        var effort = reasoningEffort
        if let carried = effort, case .array(let efforts)? = row["supported_reasoning_efforts"],
           !efforts.isEmpty, !efforts.contains(.string(carried)) {
            guard !explicit else {
                throw ToolFailureError("\(model) on \(route) does not take thinking \(carried) now. Read Providers and choose again.", effects: .none)
            }
            effort = row["default_reasoning_effort"]?.stringValue
        }
        let fastUnsupported = serviceTier == "priority" && row["supports_fast"] != .bool(true)
        if explicit, fastUnsupported {
            throw ToolFailureError("\(model) on \(route) does not offer Fast now. Read Providers and choose again.", effects: .none)
        }
        return (effort, fastUnsupported ? "default" : serviceTier)
    }
    public func saveSurfaceConfiguration(
        surface: String,
        model: String?,
        reasoningEffort: String?,
        serviceTier: String?
    ) async throws {
        _ = try await saveSurfaceConfigurations(
            surfaces: ProviderSurfaceGroups.members(of: surface), model: model,
            reasoningEffort: reasoningEffort, serviceTier: serviceTier, providerId: nil
        )
    }
    private func saveSurfaceConfigurations(
        surfaces: [String],
        model: String?,
        reasoningEffort: String?,
        serviceTier: String?,
        providerId: String?,
        seedMissingControls: Bool = false,
        reconcilePinnedModelWithProvider: Bool = false,
        clearOverride: Bool = false,
        adoptingConnectedProvider: Bool = false,
        expectedRevision: Double? = nil,
        expectedChatChoice: ProviderTurnChoice? = nil
    ) async throws -> ProviderGroupWriteResult {
        guard !surfaces.isEmpty, surfaces.allSatisfy(MODEL_SURFACES.contains),
              !clearOverride || !surfaces.contains("chat") else { throw ProviderRoutingError.invalidRequest }
        try validateSurfaceProvider(providerId)
        let validateSelection: (@Sendable (String, String, String?) throws -> Void)?
        if clearOverride || (model == nil && reasoningEffort == nil) { validateSelection = nil }
        else { validateSelection = try await self.selectionValidator(reasoningEffort: reasoningEffort) }
        try FileManager.default.createDirectory(
            at: surfaceTransactionPath.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let transactionPath = surfaceTransactionPath
        return try await DurableFiles.withFileLock(transactionPath) {
            try await self.reconcilePendingSurfaceConfigurationLocked()
            try await self.validateExpectedChatChoice(expectedRevision: expectedRevision, expectedChatChoice: expectedChatChoice)
            let originalSurfaces = try Self.loadSurfacePreferencesChecked(at: self.surfacesPath)
            let savedActive = try Self.loadActiveProviderStateChecked(at: self.activeProviderPath)
            let originalActive = savedActive.mapValues(JSONValue.string)
            let active = savedActive
            let available = adoptingConnectedProvider ? Set(ProviderRegistry.connectableProviderIds.filter {
                self.providerReadiness(id: $0).ready
            }) : []
            if adoptingConnectedProvider, !available.contains(providerId ?? "") {
                return try await self.groupWriteResult(surfaces: [], surfaceRoot: originalSurfaces, activeRoot: originalActive)
            }
            let current = try await self.previewProposedSurfaceConfiguration(
                surfaces: surfaces, originalSurfaces: originalSurfaces, active: active,
                model: model, reasoningEffort: reasoningEffort, serviceTier: serviceTier,
                providerId: providerId, clearOverride: clearOverride
            )
            let (intendedSurfaces, intendedActive) = try await self.prepareSurfaceConfigurationWrite(
                surfaces: surfaces, originalSurfaces: originalSurfaces, originalActive: originalActive, active: active,
                model: model, reasoningEffort: reasoningEffort, serviceTier: serviceTier, providerId: providerId,
                seedMissingControls: seedMissingControls, reconcilePinnedModelWithProvider: reconcilePinnedModelWithProvider,
                clearOverride: clearOverride, adoptingConnectedProvider: adoptingConnectedProvider, available: available,
                current: current, validateSelection: validateSelection
            )
            return try await self.commitSurfaceConfigurationWrite(
                surfaces: surfaces, originalSurfaces: originalSurfaces, originalActive: originalActive,
                intendedSurfaces: intendedSurfaces, intendedActive: intendedActive
            )
        }
    }

    private func validateSurfaceProvider(_ providerId: String?) throws {
        if let providerId {
            guard ProviderRegistry.connectableProviderIds.contains(where: {
                Self.normalizeProviderId($0) == Self.normalizeProviderId(providerId)
            }) else {
                throw ProviderRoutingError.providerNotFound
            }
            let configuration = try Self.loadProviderStateObjectChecked(
                at: providersDir.appendingPathComponent("\(providerId).json"), description: "provider configuration"
            )
            try Self.validateProviderConfiguration(configuration)
            let readiness = providerReadiness(id: providerId)
            guard readiness.ready else {
                throw ProviderRoutingError.configurationFailed(readiness.detail)
            }
        }
    }

    private nonisolated func validateExpectedChatChoice(
        expectedRevision: Double?, expectedChatChoice: ProviderTurnChoice?
    ) async throws {
        if let expectedRevision {
            let state = try self.checkedPickerStateLocked()
            let snapshot = try await self.selectionRoutingSnapshot(
                surfaces: state.surfaces, active: state.active, revision: state.revision, preview: false)
            let choice: ProviderTurnChoice?
            if let preference = snapshot.preferences["chat"], let provider = snapshot.activeProviders["chat"] {
                choice = .init(provider: provider, model: preference.model, reasoningEffort: preference.reasoningEffort,
                               fast: preference.serviceTier == "priority")
            } else { choice = nil }
            guard state.revision == expectedRevision, choice == expectedChatChoice else {
                throw ProviderRoutingError.configurationFailed("The Chat choice changed while editing. Read Providers and choose again.")
            }
        }
    }

    private nonisolated func previewProposedSurfaceConfiguration(
        surfaces: [String], originalSurfaces: [String: JSONValue], active: [String: String],
        model: String?, reasoningEffort: String?, serviceTier: String?, providerId: String?, clearOverride: Bool
    ) async throws -> ProviderRoutingSnapshot? {
        var proposedSurfaces = originalSurfaces
        var proposedActive = active
        if !clearOverride {
            for surface in surfaces {
                var fields: [String: JSONValue] = [:]
                if case .object(let saved)? = proposedSurfaces[surface] { fields = saved }
                if let model { fields["model"] = .string(model) }
                if let reasoningEffort { fields["reasoningEffort"] = .string(reasoningEffort) }
                if let serviceTier { fields["serviceTier"] = .string(serviceTier) }
                proposedSurfaces[surface] = .object(fields)
                if let providerId { proposedActive[surface] = providerId }
            }
        }
        return !clearOverride ? try await self.selectionRoutingSnapshot(
            surfaces: proposedSurfaces, active: proposedActive, preview: false
        ) : nil
    }

    private nonisolated func prepareSurfaceConfigurationWrite(
        surfaces: [String], originalSurfaces: [String: JSONValue], originalActive: [String: JSONValue], active: [String: String],
        model: String?, reasoningEffort: String?, serviceTier: String?, providerId: String?, seedMissingControls: Bool,
        reconcilePinnedModelWithProvider: Bool, clearOverride: Bool, adoptingConnectedProvider: Bool,
        available: Set<String>, current: ProviderRoutingSnapshot?,
        validateSelection: (@Sendable (String, String, String?) throws -> Void)?
    ) async throws -> (surfaces: [String: JSONValue], active: [String: JSONValue]) {
        var soleConnected: String?
        if validateSelection != nil { soleConnected = await self.soleConnectedProviderID() }
        func savedInSlot(_ surface: String, _ route: String) -> String? {
            self.savedModelInSlot(surface, route: route, surfaces: originalSurfaces, active: active, soleConnectedRoute: soleConnected)
        }
        var surfaceRoot = originalSurfaces
        var activeRoot = originalActive
        for surface in surfaces {
            if adoptingConnectedProvider {
                let assignment = (active[surface] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if available.contains(assignment) || (surface != "chat" && assignment.isEmpty) { continue }
            }
            let clearOverride = clearOverride || (adoptingConnectedProvider && surface != "chat")
            if !clearOverride, let route = providerId ?? current?.activeProviders[surface],
               route == "openrouter", let picked = model ?? current?.preferences[surface]?.model,
               let refusal = await self.botChoiceRejection(provider: route, model: picked,
                    reasoningEffort: reasoningEffort ?? current?.preferences[surface]?.reasoningEffort) {
                throw ProviderRoutingError.configurationFailed(refusal)
            }
            if let model, !clearOverride {
                guard let route = providerId ?? current?.activeProviders[surface],
                      ProviderRegistry.connectableProviderIds.contains(where: {
                          Self.normalizeProviderId($0) == Self.normalizeProviderId(route)
                      }),
                      !Self.normalizeModelIdStatic(model).isEmpty else {
                    throw ProviderRoutingError.configurationFailed("Choose a valid model on a configured account.")
                }
                if let family = self.inferProviderForModel(model), !Self.providerCanServeModel(route, inferredProvider: family) {
                    throw ProviderRoutingError.configurationFailed("\(route) does not serve \(model). Pick a model that account offers.")
                }
                try validateSelection?(route, model, savedInSlot(surface, route))
            } else if reasoningEffort != nil, !clearOverride,
                      let route = providerId ?? current?.activeProviders[surface],
                      let selected = current?.preferences[surface]?.model {
                try validateSelection?(route, selected, savedInSlot(surface, route))
            }
            var surfacesUntouched = false
            if reconcilePinnedModelWithProvider, !clearOverride, model == nil, let providerId {
                let (models, _, _) = Self.parseSurfacesFile(.object(surfaceRoot))
                if let pinned = Self.stringFrom(models, key: surface),
                   let inferred = self.inferProviderForModel(pinned),
                   !Self.providerCanServeModel(providerId, inferredProvider: inferred) {
                    throw ProviderRoutingError.configurationFailed("""
                        \(providerId) does not serve the saved model \(pinned). Choose the account and model together in Providers; no setting \
                        changed.
                        """)
                }
                surfacesUntouched = true
            }
            if !clearOverride, let route = providerId ?? current?.activeProviders[surface],
               Self.normalizeProviderId(route) == "openrouter",
               let selectedModel = model ?? current?.preferences[surface]?.model,
               let effort = reasoningEffort ?? current?.preferences[surface]?.reasoningEffort,
               let rejection = await self.botChoiceRejection(provider: route, model: selectedModel, reasoningEffort: effort) {
                throw ProviderRoutingError.configurationFailed(rejection)
            }
            var updatedSurfaces = surfacesUntouched ? surfaceRoot : Self.updatedSurfaceRoot(
                surfaceRoot,
                surface: surface,
                model: model,
                reasoningEffort: reasoningEffort ?? (seedMissingControls ? current?.preferences[surface]?.reasoningEffort : nil),
                serviceTier: serviceTier ?? (seedMissingControls ? current?.preferences[surface]?.serviceTier : nil),
                seedMissingControls: seedMissingControls
            )
            if clearOverride {
                updatedSurfaces = surfaceRoot
                updatedSurfaces.removeValue(forKey: surface)
            }
            var updatedActive = Self.updatedActiveRoot(
                activeRoot,
                surface: surface,
                providerId: providerId ?? ""
            )
            if clearOverride {
                updatedActive = activeRoot
                updatedActive.removeValue(forKey: surface)
            }
            surfaceRoot = updatedSurfaces
            activeRoot = providerId == nil && !clearOverride ? activeRoot : updatedActive
        }
        return (surfaceRoot, activeRoot)
    }

    private nonisolated func commitSurfaceConfigurationWrite(
        surfaces: [String], originalSurfaces: [String: JSONValue], originalActive: [String: JSONValue],
        intendedSurfaces: [String: JSONValue], intendedActive: [String: JSONValue]
    ) async throws -> ProviderGroupWriteResult {
        let changed = surfaces.filter {
            originalSurfaces[$0] != intendedSurfaces[$0] || originalActive[$0] != intendedActive[$0]
        }
        guard intendedSurfaces != originalSurfaces || intendedActive != originalActive else {
            try await self.validatePickerSelection(surfaces, surfaces: intendedSurfaces, active: intendedActive)
            return try await self.groupWriteResult(surfaces: [], surfaceRoot: intendedSurfaces, activeRoot: intendedActive)
        }
        let pending = PendingSurfaceConfiguration(
            surfacesBaseHash: try Self.fileSHA256(self.surfacesPath),
            activeBaseHash: try Self.fileSHA256(self.activeProviderPath),
            surfaces: intendedSurfaces,
            active: intendedActive
        )
        try await self.commitPickerStateLocked(pending, validating: surfaces, write: .selection(changed: changed))
        return try await self.groupWriteResult(surfaces: changed, surfaceRoot: intendedSurfaces, activeRoot: intendedActive)
    }
    private func pickerWriteFailure(_ error: Error, pending: PendingSurfaceConfiguration, changed: [String]) -> ProviderGroupWriteFailure {
        var committed: [String] = []
        var waiting: [String] = []
        var unknown: [String] = []
        var details = [error.localizedDescription]
        for (path, target, baseHash) in [(surfacesPath, pending.surfaces, pending.surfacesBaseHash),
                                          (activeProviderPath, pending.active, pending.activeBaseHash)] {
            do {
                if try ProviderStateValidation.dataIfPresent(at: path) == nil {
                    if baseHash == nil { waiting.append(path.path) }
                    else {
                        unknown.append(path.path)
                        details.append("\(path.path) is missing after a previously present projection")
                    }
                } else if try Self.loadProviderStateObjectChecked(at: path, description: "provider selection projection") == target {
                    committed.append(path.path)
                } else if try Self.fileSHA256(path) == baseHash {
                    waiting.append(path.path)
                } else {
                    unknown.append(path.path)
                    details.append("\(path.path) conflicts with the forward intent")
                }
            } catch {
                unknown.append(path.path)
                details.append("\(path.path) readback is unavailable: \(error.localizedDescription)")
            }
        }
        let intentStatus: String
        do {
            if let data = try ProviderStateValidation.dataIfPresent(at: surfaceTransactionPath) {
                intentStatus = try JSONValue.parse(data) == pending.json ? "retained" : "conflicting"
            } else { intentStatus = "absent" }
        } catch {
            intentStatus = "unavailable"
            details.append("Intent readback is unavailable: \(error.localizedDescription)")
        }
        details.append("""
            Forward intent \(intentStatus) at \(surfaceTransactionPath.path); committed: \(committed.joined(separator: ", ")); pending: \
            \(waiting.joined(separator: ", ")); unknown: \(unknown.joined(separator: ", ")).
            """)
        return ProviderGroupWriteFailure(detail: details.joined(separator: " "),
            forwardIntent: pending.json, intentStatus: intentStatus,
            projectionsCommitted: committed, projectionsPending: waiting, projectionsUnknown: unknown,
            surfacesPendingRecovery: intentStatus == "absent" && waiting.isEmpty && unknown.isEmpty ? [] : changed)
    }
    enum PickerWrite: Sendable {
        case selection(changed: [String])
        case reconstruction
    }

    func commitPickerStateLocked(_ pending: PendingSurfaceConfiguration, validating surfaces: [String], write: PickerWrite) async throws {
        try validatePickerSelection(surfaces, surfaces: pending.surfaces, active: pending.active)
        try Task.checkCancellation()
        if case .reconstruction = write { try preserveRoutingRepairInputLocked() }
        do {
            try await DurableFiles.writeJSON(pending.json, to: surfaceTransactionPath)
            try await reconcilePendingSurfaceConfigurationLocked()
        } catch {
            if case .selection(let changed) = write { throw pickerWriteFailure(error, pending: pending, changed: changed) }
            throw error
        }
    }

    private func validatePickerSelection(_ requested: [String], surfaces: [String: JSONValue], active: [String: JSONValue]) throws {
        let routing = try selectionRoutingSnapshot(surfaces: surfaces, active: Self.loadActiveProviderObjectChecked(active))
        for surface in requested {
            if let fault = routing.unusablePickNotice(for: surface) {
                throw ProviderRoutingError.configurationFailed(fault)
            }
        }
    }
    private func groupWriteResult(
        surfaces: [String], surfaceRoot: [String: JSONValue], activeRoot: [String: JSONValue]
    ) throws -> ProviderGroupWriteResult {
        let revision = try checkedPickerStateLocked().revision
        let active = activeRoot.compactMapValues { value -> String? in
            guard case .string(let id) = value else { return nil }
            return id
        }
        return ProviderGroupWriteResult(
            surfacesChanged: surfaces,
            snapshot: try selectionRoutingSnapshot(
                surfaces: surfaceRoot,
                active: active, revision: revision, preview: false
            )
        )
    }
    func selectionRoutingSnapshot(surfaces: [String: JSONValue], active: [String: String], revision: Double = 0,
        preview: Bool = false) throws -> ProviderRoutingSnapshot {
        let cache = providerConfigCache(for: Set(ProviderRegistry.connectableProviderIds).union(active.values))
        return try routingSnapshot(
            surfaces: surfaces, activeProviders: active,
            soleConnectedRoute: soleConnectedProviderID(cache: cache),
            configCache: cache, revision: revision, preview: preview
        )
    }
    public func adoptConnectedProvider(_ providerId: String) async throws -> ProviderGroupWriteResult {
        try await saveSurfaceConfigurations(
            surfaces: MODEL_SURFACES, model: nil, reasoningEffort: nil,
            serviceTier: nil, providerId: providerId,
            reconcilePinnedModelWithProvider: true, adoptingConnectedProvider: true
        )
    }
}
