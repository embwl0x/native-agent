import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import Foundation
import ProviderRouting
// Blueprint: | `ProvidersFacade+Accounts.swift` | Checked account contracts, inheritance and committed routing publication |
@MainActor
extension ProvidersFacade {

    public enum SettingsRefreshOutcome: Sendable {
        case loaded(ProviderSettingsSnapshot)
        case failed(String)
    }

    public func refreshSettings(refreshCatalog: Bool, cause: @escaping (Error, String) -> String) async -> SettingsRefreshOutcome {
        guard refreshCatalog else {
            defer { refreshAccountModelsInBackground() }
            return await loadSettings(refreshCatalog: false, cause: cause)
        }
        guard catalogRefreshTask == nil else { return .failed("The model catalog is already being refreshed.") }
        catalogRefreshStarted = Date()
        let task = Task<SettingsRefreshOutcome, Never> {
            defer {
                catalogRefreshTask = nil
                catalogRefreshStarted = nil
                refreshFace()
            }
            let result = await loadSettings(refreshCatalog: true, cause: cause)
            return Task.isCancelled ? .failed("Model catalog refresh cancelled.") : result
        }
        catalogRefreshTask = task
        refreshFace()
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    public func cancelCatalogRefresh() async -> String {
        guard let task = catalogRefreshTask else { return "No model catalog refresh is running." }
        task.cancel()
        _ = await task.value
        return "Model catalog refresh cancelled."
    }

    private func loadSettings(refreshCatalog: Bool, cause: (Error, String) -> String) async -> SettingsRefreshOutcome {
        return await settingsReads.read {
            await readSettings(refreshCatalog: refreshCatalog, cause: cause)
        } publish: { outcome in
            guard !Task.isCancelled else { return }
            switch outcome {
            case .loaded(let settings): publishSettings(settings)
            case .failed(let detail): publishSettingsFailure(detail)
            }
        }
    }

    private func readSettings(refreshCatalog: Bool, cause: (Error, String) -> String) async -> SettingsRefreshOutcome {
        do {
            try Task.checkCancellation()
            let facade = self
            var catalog: ModelCatalogResponse?
            var catalogError: String?
            do { catalog = try await facade.modelCatalog(refresh: refreshCatalog) }
            catch { catalogError = cause(error, refreshCatalog ? "refresh the model list" : "load the model list") }
            try Task.checkCancellation()
            let snapshot = try await facade.routing.checkedProviderSnapshot()
            let asking = askingModelRoutes
            let providers = try await Task.detached(priority: .userInitiated) {
                try ProvidersFacade.connections(from: snapshot)
            }.value.map { account in
                var account = account
                if !refreshCatalog, asking.contains(account.provider_id), account.auth_status.eligible, account.offeredModels.isEmpty {
                    account.models_note = FirstPartyModelDiscovery.askingSentence(route: account.provider_id)
                }
                return account
            }
            return .loaded(await settingsSnapshot(
                routing: snapshot.routing,
                providers: providers,
                catalog: catalog,
                catalogError: catalogError,
                rowSet: snapshot.rowSet
            ))
        } catch {
            return SettingsRefreshOutcome.failed(cause(error, "read the accounts"))
        }
    }

    @concurrent private nonisolated func settingsSnapshot(
        routing: ProviderRoutingSnapshot, providers: [ProviderInfo], catalog: ModelCatalogResponse?,
        catalogError: String?, rowSet: ProviderSurfaceRowSet
    ) async -> ProviderSettingsSnapshot {
        var choices: [String: [String: Bool]] = [:]
        var unavailableModels: [String: Bool] = [:]
        for (surface, preference) in routing.preferences {
            let providerID = routing.activeProviders[surface] ?? ""
            if choices[providerID]?[preference.model] == nil {
                choices[providerID, default: [:]][preference.model] = Self.savedModelIsKnownAbsent(
                    providerId: providerID, model: preference.model, providers: providers, dataRoot: dataRoot)
            }
            unavailableModels[surface] = choices[providerID]?[preference.model]
        }
        return ProviderSettingsSnapshot(
            routing: routing, providers: providers, catalog: catalog, catalogError: catalogError,
            rowSet: rowSet,
            unavailableModels: unavailableModels,
            oauthStatuses: Dictionary(uniqueKeysWithValues: ["openai_oauth_direct", "anthropic_oauth_direct", "xai_oauth_direct"].map {
                ($0, NativeOAuthFlow.signInStatus(providerID: $0, dataRoot: dataRoot))
            }),
            codexCLISessionOffer: NativeOAuthFlow.codexCLISessionOffer(dataRoot: dataRoot)
        )
    }

    func publishCommittedRouting(_ routing: ProviderRoutingSnapshot) async {
        if let settings, settings.routing.revision > routing.revision { return }
        settingsReads.write {}
        retireSessionReads()
        guard let settings else { return }
        _ = await settingsReads.read {
            await settingsSnapshot(routing: routing, providers: settings.providers, catalog: settings.catalog,
                                   catalogError: settings.catalogError, rowSet: settings.rowSet)
        } publish: { publishSettings($0) }
    }
}

extension ProvidersFacade {
    public var hasReadyConnection: Bool { connections.contains { $0.auth_status.eligible } }

    public func selection(for surface: String) -> ProviderTurnChoice {
        let preference = settings?.preferences[surface]
        return ProviderTurnChoice(provider: settings?.activeProviders[surface] ?? "",
            model: preference?.model ?? "", reasoningEffort: preference?.reasoningEffort ?? "",
            fast: preference?.serviceTier == "priority")
    }

    public var chatCanBegin: Bool { settings?.chatCanBegin == true }

}

extension ProvidersFacade {
    private nonisolated static let dynamicCatalogProviders: Set<String> = ["openrouter", "moonshot"]

    private nonisolated static func savedModelIsKnownAbsent(providerId: String, model: String, providers: [ProviderInfo], dataRoot: URL) -> Bool {
        if providerId == "openrouter" {
            return OpenRouterModelCatalog.cachedAvailability(
                of: model,
                dataRoot: dataRoot
            ) == .unavailable
        }
        guard !Self.dynamicCatalogProviders.contains(providerId) else { return false }
        guard let provider = providers.first(where: { $0.provider_id == providerId }),
              !provider.models.isEmpty else {
            return false
        }
        if FirstPartyModelDiscovery.isLiveRoute(providerId) {
            return !FirstPartyModelCatalog.routeCarries(model, providerID: providerId, dataRoot: dataRoot)
        }
        return !provider.models.contains(where: { $0.id == model })
    }

}

extension ProvidersFacade {
    private nonisolated static let emptySelection = ProviderTurnChoice(provider: "codex", model: "", reasoningEffort: "", fast: false)

    public nonisolated static func leadSurface(_ group: ProviderSurfaceGroup, selections: [String: ProviderTurnChoice]) -> String {
        if group.surfaces.contains("chat") { return "chat" }
        guard var lead = group.surfaces.first else { return "chat" }
        var counts: [ProviderTurnChoice: Int] = [:]
        for surface in group.surfaces { counts[(selections[surface] ?? emptySelection), default: 0] += 1 }
        var best = counts[(selections[lead] ?? emptySelection)] ?? 0
        for surface in group.surfaces.dropFirst() {
            let count = counts[(selections[surface] ?? emptySelection)] ?? 0
            if count > best { best = count; lead = surface }
        }
        return lead
    }

    public nonisolated static func groupIsMixed(_ group: ProviderSurfaceGroup, selections: [String: ProviderTurnChoice],
        explicitSurfaces: Set<String>) -> Bool {
        guard groupHasOverride(group, explicitSurfaces: explicitSurfaces), let first = group.surfaces.first.map({ selections[$0] ?? emptySelection }) else {
            return false
        }
        return group.surfaces.dropFirst().contains { (selections[$0] ?? emptySelection) != first }
    }

    public nonisolated static func groupHasOverride(_ group: ProviderSurfaceGroup, explicitSurfaces: Set<String>) -> Bool {
        group.surfaces.contains { $0 != "chat" && explicitSurfaces.contains($0) }
    }

}
extension ProvidersFacade {
    nonisolated static func effortLabels(_ catalog: ModelCatalogResponse?) -> [String: ReasoningEffortOption] {
        Dictionary((catalog?.reasoningEfforts ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    nonisolated static func reasoningOptions(_ supported: [String], labels: [String: ReasoningEffortOption]) -> [ReasoningEffortOption] {
        return supported.map { effort in
            labels[effort] ?? ReasoningEffortOption(
                id: effort,
                label: effort == "xhigh" ? "XHigh" : effort.capitalized,
                description: nil
            )
        }
    }
}

extension ChatComposerModelGroup {
    public static func groups(
        connections: [ProviderInfo], catalog: ModelCatalogResponse?, providerID: String, selectedModel: String? = nil
    ) -> [Self] {
        var catalogById: [String: ModelCatalogItem] = [:]
        for model in catalog?.models ?? [] where catalogById[model.id] == nil {
            catalogById[model.id] = model
        }
        let groups: [ChatComposerModelGroup] = connections
            .filter {
                $0.provider_id == "codex"
                    || $0.auth_status.eligible
                    || $0.provider_id == providerID
            }
            .sorted { lhs, rhs in
                if (lhs.provider_id == providerID) != (rhs.provider_id == providerID) {
                    return lhs.provider_id == providerID
                }
                return lhs.display_name < rhs.display_name
            }
            .compactMap { provider in
                let shown = provider.models.filter { row in
                    ModelSlot.mayHold(row.id, row: row, savedInSlot: provider.provider_id == providerID ? selectedModel : nil)
                }
                let models = shown.map { item in
                    let catalogModel = catalogById[item.id]
                    return ModelCatalogItem(
                        id: item.id,
                        displayName: item.menuName,
                        description: item.offer_note ?? catalogModel?.description,
                        defaultReasoningEffort: item.default_reasoning_effort,
                        supportedReasoningEfforts: item.supported_reasoning_efforts,
                        supportsFast: item.supports_fast,
                        priority: catalogModel?.priority ?? 0
                    )
                }
                guard !models.isEmpty else { return nil }
                return ChatComposerModelGroup(
                    id: provider.provider_id,
                    provider: provider.display_name,
                    models: models, vendorGroups: vendorGroups(for: models)
                )
            }
        return groups
    }

    private static func vendorGroups(for models: [ModelCatalogItem]) -> [ChatComposerModelGroup]? {
        guard Self.splitsByVendor(models.map(\.id)) else { return nil }
        let byVendor = Dictionary(grouping: models) { String($0.id.prefix { $0 != "/" }) }
        return byVendor.keys.map {
            ChatComposerModelGroup(id: $0, provider: Self.vendorName($0), models: byVendor[$0] ?? [])
        }.sorted { $0.provider.localizedCaseInsensitiveCompare($1.provider) == .orderedAscending }
    }
}


extension ProvidersFacade {
    public static func quietProviderAccount(_ input: [String: JSONValue], in accounts: [ProviderInfo]) -> Result<ProviderInfo, QuietArgumentRefusal> {
        let id = input["provider"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let account = accounts.first(where: { $0.provider_id == id }) else {
            return .failure(QuietArgumentRefusal(AppToolExecutor.failure(
                "unknown_provider",
                (id.isEmpty ? "Pass provider" : "No account has id \(id)") + ". app {page:\"providers\"} lists them.",
                extra: ["providers": .array(accounts.map { .string($0.provider_id) })])))
        }
        return .success(account)
    }

    public static func quietFallbackModelRefusal(_ account: ProviderInfo, _ input: [String: JSONValue]) -> QuietArgumentRefusal? {
        let name = account.display_name
        guard account.auth_status.eligible else {
            return QuietArgumentRefusal(AppToolExecutor.failure(
                "not_connected",
                "\(name) is not connected, so it has no fallback model to set. Ask the user to connect it by signing in on Providers."))
        }
        let offered = account.offeredModels.map(\.id)
        let model = input["model"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let row = account.models.first { $0.id == model }
        guard ModelSlot.mayHold(model, row: row, savedInSlot: account.default_model) else {
            if offered.isEmpty || row != nil {
                return QuietArgumentRefusal(AppToolExecutor.failure("no_model_list",
                    ModelSlot.refusal(note: account.models_note, accountName: name) + " Run provider.refresh, then try again."))
            }
            return QuietArgumentRefusal(AppToolExecutor.failure(
                "bad_model",
                (model.isEmpty ? "Pass model" : "\(model) is not a model \(name) offers")
                    + ". It takes one of: \(offered.joined(separator: ", ")).",
                extra: ["argument_path": .string("args.model")]))
        }
        return nil
    }

    @MainActor
    public static func prepareQuietProvider(
        verb: String, input: [String: JSONValue], dataRoot: URL, turn: Turn,
        refresh: @escaping () async -> (accounts: [ProviderInfo], failure: String?),
        cancelRefresh: @escaping () async -> String,
        list: () async throws -> [ProviderInfo],
        test: @escaping (String) async throws -> NativeAgentShared.ProviderTestResult,
        authMode: (ProviderInfo) -> (canSave: Bool, selectedMode: String),
        configure: @escaping (String, String, String) async throws -> Void,
        reload: @escaping () async -> Void,
        disconnect: @escaping (String) async -> (ok: Bool, detail: String)
    ) async throws -> @MainActor () async throws -> JSONValue {
        let retry = " Try again; read \(AppToolExecutor.doorDoctor) if it keeps failing."
        if verb == "cancel_refresh" {
            return { try HostWords(await cancelRefresh()).answer(status: "ok") }
        }
        if verb == "refresh_models" {
            return {
                let refreshed = await refresh()
                let readBack = Date().formatted(.iso8601)
                let next = JSONValue.object(["tool": .string("app"), "input": .object(["page": .string("providers")])])
                let scope = "Account status and model lists read back at \(readBack). "
                    + "Times for prior connection checks are shown separately."
                let accounts = refreshed.accounts.map { ProviderEntry($0) }
                if let detail = refreshed.failure {
                    guard !refreshed.accounts.isEmpty else {
                        return AppToolExecutor.failure("refresh_failed", "The model refresh could not return an account readback. \(detail)." + retry,
                            extra: ["effects": .string("unknown"), "next_call": next])
                    }
                    await reload()
                    return AppToolExecutor.failure("refresh_failed", "Some model lists could not be refreshed. \(detail). " + scope + retry,
                        extra: try ProvidersAnswer(accounts: accounts, detail: nil, readBackAt: readBack).fields()
                            .merging(["effects": .string("partial"), "next_call": next]) { own, _ in own })
                }
                await reload()
                let listed = refreshed.accounts.filter { $0.auth_status.eligible }.map { "\($0.display_name) \($0.offeredModels.count)" }
                let availability = listed.isEmpty ? "The readback found no eligible accounts."
                    : "Current model counts for connected accounts: " + listed.joined(separator: ", ") + "."
                let unknown = refreshed.accounts.contains { $0.auth_status.state == "unavailable" }
                    ? " Model availability is unknown for unreadable accounts." : ""
                return try ProvidersAnswer(accounts: accounts, detail: "Model-list refresh finished. " + scope + " " + availability + unknown,
                                           readBackAt: readBack).answer(status: "ok")
            }
        }
        let accounts: [ProviderInfo]
        do { accounts = try await list() } catch {
            throw QuietArgumentRefusal(AppToolExecutor.failure("providers_unreadable", "The accounts didn't read (\(error.localizedDescription))." + retry))
        }
        if verb == "list" {
            return { try ProvidersAnswer(accounts: accounts.map { ProviderEntry($0) }, detail: nil, readBackAt: nil).answer(status: "ok") }
        }
        let account = try quietProviderAccount(input, in: accounts).get()
        let id = account.provider_id
        let name = account.display_name
        switch verb {
        case "test":
            return {
                let result: NativeAgentShared.ProviderTestResult
                do { result = try await test(id) } catch {
                    return AppToolExecutor.failure("test_failed", "The test of \(name) could not run: \(error.localizedDescription)." + retry,
                        extra: ["effects": .string("unknown")])
                }
                let verdict = result.verdict
                let detail: String
                switch verdict {
                case .passed:
                    detail = "\(name) answered the check." + (result.error.map { " " + NativeAppSecretRedactor.redactText($0) } ?? "")
                case .failed:
                    let problem = NativeAppSecretRedactor.redactText(result.error ?? result.detail ?? "The check failed.")
                    detail = result.cause.flatMap(ProviderFailure.decoded) == .authExpired
                        ? "\(name) rejected the saved connection. Ask the user to reconnect in Providers." : problem
                case .missingCredential: detail = "\(name) needs an API key before its connection can be tested."
                case .unsupported: detail = "\(name) has no connection test, so nothing was checked. \(result.detail ?? "")"
                case .unrecognized: detail = "The connection test for \(name) returned an unrecognized result."
                }
                return try ProviderTestAnswer(works: verdict.tested ? verdict == .passed : nil, tested: verdict.tested, id: id, name: name,
                                              modelUsed: result.model_used, detail: detail).answer(status: "ok")
            }
        case "set_default_model":
            if let refusal = quietFallbackModelRefusal(account, input) { throw refusal }
            let model = input["model"]?.scalarText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let mode = authMode(account)
            guard mode.canSave else {
                throw QuietArgumentRefusal(AppToolExecutor.failure(
                    "sign_in_method_unclear",
                    """
                        \(name)'s saved sign-in method isn't one its sheet can keep, so nothing was changed. Ask the user to open \(name) in \
                        Providers.
                        """))
            }
            let old = account.default_model ?? ""
            return {
                do {
                    try await configure(id, mode.selectedMode, model)
                } catch {
                    return AppToolExecutor.failure("save_failed", "\(name)'s fallback model was not saved: \(error.localizedDescription)." + retry,
                        extra: ["effects": .string("unknown")])
                }
                await reload()
                return try ProviderEntry(account, connected: account.auth_status.eligible, fallbackModel: model, authState: account.auth_status.state,
                    detail: "\(name) now falls back to \(model) wherever no other model is chosen for it.", changed: old != model).answer(status: "ok")
            }
        case "disconnect":
            return {
                let outcome = await disconnect(id)
                guard outcome.ok else {
                    return AppToolExecutor.failure("disconnect_failed",
                        "\(outcome.detail) app {page:\"providers\"} shows where \(name) stands.",
                        extra: ["id": .string(id), "effects": .string("unknown")])
                }
                BodyDecidedRow.post(turn: turn, requester: "Full Mac", tool: "provider.disconnect \(id)",
                                       sessionID: input["__session_id"]?.scalarText,
                                       dataRoot: dataRoot)
                return try ProviderEntry(account, connected: false, fallbackModel: account.default_model, authState: "disconnected",
                    detail: "\(name) is disconnected. \(outcome.detail) Signing back in is the owner's.", changed: true).answer(status: "ok")
            }
        default:
            throw QuietArgumentRefusal(AppToolExecutor.failure("unknown_verb", "No provider verb is called \(verb)."))
        }
    }
}
