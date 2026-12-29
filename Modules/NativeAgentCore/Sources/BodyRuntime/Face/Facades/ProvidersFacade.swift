import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `ProvidersFacade.swift` | Publish checked session controls and observed usage when routing, helper settings or the provider receipt changes |

@MainActor
public final class ProvidersFacade {
    public nonisolated let dataRoot: URL

    public var connections: [ProviderInfo] { settings?.providers ?? [] }
    public var catalog: ModelCatalogResponse? { settings?.catalog }
    public private(set) var settings: ProviderSettingsSnapshot?
    public private(set) var settingsError: String?
    lazy var settingsReads = LatestRead()
    weak var facePages: PartFaces?
    var providerProbeStarts: [String: Date] = [:]
    var catalogRefreshStarted: Date?
    var catalogRefreshTask: Task<SettingsRefreshOutcome, Never>?
    private var missingModelRoutesTask: Task<Void, Never>?
    private var modelListReads: [UUID: Set<String>] = [:]
    var askingModelRoutes: Set<String> { Set(modelListReads.values.joined()) }
    private var sessionReads: [String: LatestRead] = [:]
    private var sessionWatches: [UUID: (session: String, issue: String?)] = [:]
    private var faceDeliveries: [UUID: FaceDeliveryReceipt] = [:]
    public func observeSession(_ sessionID: String, reader: UUID) async {
        var paths = ["providers/surfaces.json", "providers/active.json", "providers",
                     "chat/session_state/\(sessionID)/provider_usage.json"]
        if let id = BotDefinition.id(forSession: sessionID) {
            paths.append("bots/definitions/\(id.uuidString).json")
        }
        let changes = FileChangeEvents(paths: paths.map { dataRoot.appendingPathComponent($0) }, emitInitial: false)
        defer { changes.cancel() }
        let armed = await changes.waitUntilArmed()
        guard !Task.isCancelled else { return }
        func failure() -> String {
            changes.armingFailure?.localizedDescription ?? "I couldn't follow changes to this conversation's settings."
        }
        sessionWatches[reader] = (sessionID, armed ? nil : failure())
        if settings == nil || settingsError != nil {
            _ = await refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
        } else { await accountEvents?.reconcile() }
        await refreshSession(sessionID)
        guard armed else { return }
        for await _ in changes.stream { await refreshSession(sessionID) }
        guard !Task.isCancelled else { return }
        sessionWatches[reader] = (sessionID, failure())
        await refreshSession(sessionID)
    }

    public func releaseSession(reader: UUID) async {
        guard let watch = sessionWatches.removeValue(forKey: reader) else { return }
        if watchIssue(watch.session) != nil { await refreshSession(watch.session) }
    }

    private func watchIssue(_ session: String) -> String? {
        var failure: String?
        for watch in sessionWatches.values where watch.session == session {
            guard let issue = watch.issue else { return nil }
            failure = issue
        }
        return failure
    }

    @discardableResult
    public func refreshSession(_ sessionID: String) async -> ProviderSessionPresentation {
        let read = sessionReads[sessionID] ?? LatestRead()
        sessionReads[sessionID] = read
        let menu = ComposerMenuInputs(settings)
        let watchIssue = self.watchIssue(sessionID)
        return await read.read({ await self.readSession(sessionID, menu: menu, watchIssue: watchIssue) }, publish: {
            faceChanges.yield(.session(sessionID, $0, preparedWith: menu))
        })
    }

    public func deliverFaces() async throws {
        let id = UUID()
        let receipt = FaceDeliveryReceipt()
        faceDeliveries[id] = receipt
        defer { faceDeliveries.removeValue(forKey: id) }
        if case .terminated = faceChanges.yield(.delivery(receipt)) { await receipt.close() }
        try await receipt.wait()
    }

    @concurrent nonisolated func sessionSelection(_ sessionID: String) async
        -> (contract: ProviderHelperPresentation?, choice: ProviderTurnChoice?, error: String?) {
        if let helper = await BotChatContract.checked(sessionID, dataRoot: dataRoot) {
            return (.init(name: helper.name, model: helper.model), helper.choice, helper.modelChoiceProblem)
        }
        do {
            let routing = try await self.routing.checkedRoutingSnapshot()
            let choice = routing.preferences["chat"].map {
                ProviderTurnChoice(provider: routing.activeProviders["chat"] ?? "", model: $0.model,
                                   reasoningEffort: $0.reasoningEffort, fast: $0.serviceTier == "priority")
            }
            return (nil, choice, nil)
        } catch {
            return (nil, nil, error.localizedDescription)
        }
    }

    @concurrent private nonisolated func readSession(_ sessionID: String, menu: ComposerMenuInputs, watchIssue: String?) async -> ProviderSessionPresentation {
        let selection = await sessionSelection(sessionID)
        var context: SessionContextStatus?
        var issue = selection.error
        if !sessionID.isEmpty, selection.contract == nil, let choice = selection.choice {
            do {
                context = try RuntimeReadouts.getSessionContext(sessionId: sessionID,
                    model: choice.model, providerID: choice.provider, dataRoot: dataRoot)
            } catch {
                issue = error.localizedDescription
            }
        }
        return ProviderSessionPresentation(controls: .init(contract: selection.contract, choice: selection.choice,
            providerGroups: [], models: [:]), context: context, error: issue ?? watchIssue).prepared(with: menu)
    }

    func retireSessionReads() {
        for read in sessionReads.values { read.write {} }
        faceChanges.yield(.retireSessions)
    }

    func refreshSessionsAfterRoutingWrite() async {
        for id in Array(sessionReads.keys) { _ = await refreshSession(id) }
    }
    private var accountModelRefreshTask: Task<Void, Never>?
    private var accountEvents: EventDeadlinePhysiology.ReadEvents?
    private var accountModelUpdatesTask: Task<Void, Never>?

    public enum ChatBrainSaveResult: Equatable, Sendable {
        case unchanged(ProviderTurnChoice)
        case saved(ProviderTurnChoice)
        case failed(message: String, cause: String? = nil)
    }

    public internal(set) var isSavingChatBrain = false {
        didSet { faceChanges.yield(.status(saving: isSavingChatBrain)) }
    }
    public var chatBrainCanonicalSelection: ProviderTurnChoice? {
        settings.flatMap { $0.preferences["chat"] }.map {
            ProviderTurnChoice(provider: settings?.activeProviders["chat"] ?? "",
                model: $0.model, reasoningEffort: $0.reasoningEffort, fast: $0.serviceTier == "priority")
        }
    }
    var chatBrainPendingSave: (generation: UInt64, selection: ProviderTurnChoice)?
    var chatBrainSaveGeneration: UInt64 = 0
    var chatBrainLastSaveResult: (generation: UInt64, result: ChatBrainSaveResult)?
    var chatBrainSaveTask: Task<Void, Never>?

    private nonisolated let faceChanges: AsyncStream<ProviderFaceChange>.Continuation
    private nonisolated let faceProjectionTask: Task<Void, Never>

    public nonisolated init(dataRoot: URL, settingsFeed: SettingsFeedProjection, interactions: InlineInteractionCoordinator) {
        self.dataRoot = dataRoot
        let (changes, input) = AsyncStream.makeStream(of: ProviderFaceChange.self)
        faceChanges = input
        let projection = ProviderFaceProjection(feed: settingsFeed, interactions: interactions)
        faceProjectionTask = Task { await projection.consume(changes) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.accountModelUpdatesTask = Task { [weak self] in
                let events = await EventDeadlinePhysiology.readEvents(
                    paths: ProviderRouter.choicePaths(dataRoot: dataRoot),
                    notifications: [ChatGPTAccountModelRefresh.DidRefresh.name, ProviderHolds.DidChange.name],
                    directoryFiles: { _ in try ProviderRouter.observationPaths(dataRoot: dataRoot) })
                self?.accountEvents = events
                _ = await self?.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
                self?.startAskingMissingModelLists()
                for await _ in events.stream {
                    guard !Task.isCancelled, let self else { break }
                    _ = await self.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
                }
                await events.cancel()
            }
        }
    }

    func publishSettings(_ snapshot: ProviderSettingsSnapshot) {
        settings = snapshot
        settingsError = nil
        faceChanges.yield(.snapshot(snapshot))
        refreshFace()
    }

    func publishSettingsFailure(_ detail: String) {
        settingsError = detail
        faceChanges.yield(.failure(detail))
        refreshFace()
    }

    deinit {
        for receipt in faceDeliveries.values { Task { await receipt.close() } }
        faceChanges.finish()
        faceProjectionTask.cancel()
        accountModelUpdatesTask?.cancel()
        missingModelRoutesTask?.cancel()
        catalogRefreshTask?.cancel()
    }

    public nonisolated var routing: ProviderRouter {
        ProviderRouter(dataRoot: dataRoot)
    }

    public nonisolated func fetchMissingModelListsInBackground() {
        Task { @MainActor [weak self] in self?.startAskingMissingModelLists() }
    }

    public func startAskingMissingModelLists() {
        guard catalogRefreshTask == nil, missingModelRoutesTask == nil else { return }
        let dataRoot = self.dataRoot
        missingModelRoutesTask = Task { [weak self] in
            let routes = await Task.detached(priority: .utility) { FirstPartyModelDiscovery.missingRoutes(dataRoot: dataRoot) }.value
            guard let self else { return }
            self.missingModelRoutesTask = nil
            guard !routes.isEmpty, !Task.isCancelled, self.catalogRefreshTask == nil else { return }
            let read = UUID()
            self.modelListReads[read] = Set(routes)
            self.catalogRefreshStarted = Date()
            self.catalogRefreshTask = Task { [weak self] in
                Task { [weak self] in _ = await self?.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription } }
                _ = await FirstPartyModelDiscovery.fetchMissing(dataRoot: dataRoot, routes: routes)
                self?.modelListReads[read] = nil
                self?.catalogRefreshTask = nil
                self?.catalogRefreshStarted = nil
                Task { [weak self] in _ = await self?.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription } }
                return .failed(Task.isCancelled ? "Model catalog refresh cancelled." : "The model lists were asked for.")
            }
        }
    }

    public nonisolated func fetchModelListInBackground(after providerID: String) {
        guard FirstPartyModelDiscovery.hasModelList(providerID) else { return }
        let dataRoot = self.dataRoot
        Task { @MainActor [weak self] in
            let read = UUID()
            self?.modelListReads[read] = [providerID]
            _ = await FirstPartyModelDiscovery.refresh(route: providerID, dataRoot: dataRoot)
            self?.modelListReads[read] = nil
            _ = await self?.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
        }
    }

    public nonisolated func refreshAccountModelsInBackground() {
        Task { @MainActor [weak self] in
            guard let self, self.accountModelRefreshTask == nil else { return }
            self.accountModelRefreshTask = Task {
                defer { self.accountModelRefreshTask = nil }
                do {
                    _ = try await ChatGPTAccountModelRefresh.shared.refresh(dataRoot: self.dataRoot)
                } catch {
                    nativeLog("ChatGPT account model refresh failed: %@", error.localizedDescription)
                }
            }
        }
    }
}

extension ProvidersFacade {
    public nonisolated func disconnectProvider(_ id: String) async throws -> (ok: Bool, detail: String) {
        let clearedOAuth = await NativeOAuthFlow.clearTokens(providerId: id, dataRoot: dataRoot)
        let oauthID = NativeOAuthFlow.normalizedOAuthProviderId(id)
        if oauthID == "xai_oauth_direct", !clearedOAuth {
            return (false, "Clear failed: the OAuth credential could not be removed.")
        }
        try await clearProvider(id)
        Task { _ = await NativeAgentEngine.liveDeviceSync.bridge.publishProviderCatalogStatus() }
        if ["openai_oauth_direct", "codex", "anthropic_oauth_direct"].contains(oauthID),
           !clearedOAuth {
            return (false, "Clear failed: the OAuth credential could not be removed.")
        }
        guard try routing.confirmsDisconnection(id) else {
            return (false, "Sign-out is not confirmed: saved credentials or permission to use them remain.")
        }
        do {
            let sharedRemains = try NativeOAuthFlow.sharedCodexCLISessionRemains(providerId: id)
            return (true, sharedRemains
                ? "Credentials removed. Shared Codex auth is still signed in. Sign out from Codex to remove it."
                : "Credentials removed.")
        } catch {
            return (true, "Credentials removed. Shared Codex session could not be checked: \(ProviderFailure.diagnosticDescription(error))")
        }
    }

    public func list() async throws -> (providers: [ProviderInfo], routing: ProviderRoutingSnapshot) {
        switch await refreshSettings(refreshCatalog: false, cause: { error, _ in error.localizedDescription }) {
        case .loaded(let snapshot): return (snapshot.providers, snapshot.routing)
        case .failed(let detail): throw ProviderRoutingError.underlying(detail)
        }
    }

    public nonisolated static func connections(from snapshot: ProviderCatalogSnapshot) throws -> [ProviderInfo] {
        snapshot.providers.map { provider in
            do {
                let extras: [String: JSONValue]
                if let saved = provider.extras {
                    guard case .object(let object) = saved else {
                        throw ProviderRoutingError.underlying("Provider \(provider.id) metadata is not an object; repair its catalog row.")
                    }
                    extras = object
                } else { extras = [:] }
                let modes: [String]
                if let saved = extras["auth_modes"] {
                    guard case .array(let values) = saved else {
                        throw ProviderRoutingError.underlying("Provider \(provider.id) auth_modes is not an array; repair its catalog row.")
                    }
                    modes = try values.map {
                        guard case .string(let value) = $0 else {
                            throw ProviderRoutingError.underlying("Provider \(provider.id) auth_modes contains a non-string; repair its catalog row.")
                        }
                        return value
                    }
                } else { modes = [] }
                func string(_ key: String) throws -> String? {
                    guard let raw = extras[key], raw != .null else { return nil }
                    guard case .string(let value) = raw else {
                        throw ProviderRoutingError.underlying("Provider \(provider.id) \(key) is not a string; repair its catalog row.")
                    }
                    return value
                }
                var authStatus: ProviderAuthStatus
                let models: [ProviderModelInfo]
                do {
                    authStatus = try (provider.oauthStatus ?? .null).decoded(as: ProviderAuthStatus.self)
                    models = try (provider.modelCatalog ?? .null).decoded(as: [ProviderModelInfo].self)
                } catch {
                    throw ProviderRoutingError.underlying("""
                        Provider \(provider.id) authentication/model catalog could not be read: \(error.localizedDescription). Repair the reported catalog \
                        row before using its account list.
                        """)
                }
                guard let configured = provider.configured else {
                    throw ProviderRoutingError.underlying("Provider \(provider.id) has no checked readiness result; refresh its provider catalog.")
                }
                authStatus.eligible = configured
                return try ProviderInfo(
                    provider_id: provider.id, display_name: provider.displayName ?? provider.id,
                    auth_modes: modes, auth_status: authStatus, models: models,
                    auth_mode: string("auth_mode"), default_model: string("default_model"),
                    models_note: string("models_note"), models_fetched: string("models_fetched"), connectionRevision: string("entry_revision")
                )
            } catch {
                let detail = "\(provider.id)'s catalog is unavailable: \(error.localizedDescription)"
                return ProviderInfo(provider_id: provider.id, display_name: provider.displayName ?? provider.id,
                    auth_modes: [], auth_status: ProviderAuthStatus(provider_id: provider.id, state: "unavailable",
                        detail: detail, user_info: nil, last_checked_at: nil, eligible: false),
                    models: [], models_note: detail)
            }
        }
    }

    public nonisolated func provider(id: String) async throws -> ProviderInfo {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "NativeAgentProvider", code: 400, userInfo: [
                NSLocalizedDescriptionKey: "provider id is required"
            ])
        }
        let providers = try await list().providers
        if let exact = providers.first(where: { $0.provider_id == trimmed }) {
            return exact
        }
        let lowered = trimmed.lowercased()
        if let folded = providers.first(where: { $0.provider_id.lowercased() == lowered }) {
            return folded
        }
        throw NSError(domain: "NativeAgentProvider", code: 404, userInfo: [
            NSLocalizedDescriptionKey: "provider not found: \(trimmed)"
        ])
    }
}

extension ProvidersFacade {
    @concurrent nonisolated func readCatalog(refresh: Bool) async throws -> (ProviderCatalogSnapshot, ModelCatalogResponse) {
        let refreshed = refresh ? await refreshLists() : nil
        try Task.checkCancellation()
        let snapshot = try await routing.checkedProviderSnapshot()
        let openRouterRead = refreshed?.openRouter ?? snapshot.openRouter
        let firstPartyFailures = refreshed?.firstParty ?? snapshot.firstPartyFailures
        let moonshotFailure = refreshed == nil ? snapshot.moonshotFailure : refreshed?.moonshot
        let accountRefreshError = refreshed?.account

        let firstPartyModels = (
            FirstPartyModelCatalog.publicOpenAIModels
            + FirstPartyModelCatalog.anthropicModels
            + FirstPartyModelCatalog.xAIModels
        ).enumerated().map { index, model in
            ModelCatalogItem(model, priority: 100 + index)
        }
        var refreshFailures: [String] = []
        if let accountRefreshError { refreshFailures.append("Your ChatGPT sign-in: " + accountRefreshError.localizedDescription) }
        if refresh, openRouterRead.freshness == .unavailable {
            refreshFailures.append("OpenRouter: " + (openRouterRead.failure ?? "the list could not be fetched"))
        } else if moonshotFailure != nil || !firstPartyFailures.isEmpty, let failure = openRouterRead.failure {
            refreshFailures.append("OpenRouter: " + failure)
        }
        if let moonshotFailure { refreshFailures.append("Moonshot: " + moonshotFailure) }
        refreshFailures += firstPartyFailures
        var catalogFreshness = refreshFailures.isEmpty ? openRouterRead.freshness : .staleAfterFailedRefresh
        var catalogNote = refreshFailures.isEmpty
            ? openRouterRead.note
            : "These model lists could not be fetched: " + refreshFailures.joined(separator: "; ")
        let openRouterCatalogModels = snapshot.openRouter.models
            .enumerated()
            .map { index, model in
                ModelCatalogItem(
                    id: model.id,
                    displayName: model.name,
                    description: nil,
                    defaultReasoningEffort: model.default_reasoning_effort,
                    supportedReasoningEfforts: model.supported_reasoning_efforts,
                    supportsFast: model.supports_fast,
                    priority: 1_000 + index
                )
            }
        let codexSelectableModels = snapshot.account.modelCatalogItems()
        if catalogFreshness == .unavailable, refreshFailures.isEmpty, openRouterRead.failure == nil,
           !codexSelectableModels.isEmpty || snapshot.hasLiveList {
            catalogFreshness = .cached
            catalogNote = nil
        }
        var seenBaseline = Set<String>()
        let baseline = (codexSelectableModels + firstPartyModels + openRouterCatalogModels)
            .filter { seenBaseline.insert($0.id).inserted }
        let efforts = defaultReasoningEffortOptions

        return (snapshot, ModelCatalogResponse(
            status: "ok",
            source: "first_party_capabilities_plus_signed_codex_and_openrouter",
            models: baseline,
            reasoningEfforts: efforts,
            updatedAt: (refresh && refreshFailures.isEmpty ? Date() : openRouterRead.fetchedAt).map { $0.formatted(.iso8601) },
            catalogFreshness: catalogFreshness.rawValue,
            catalogNote: catalogNote
        ))
    }

    private nonisolated func refreshLists() async -> (account: Error?, openRouter: ModelCatalogRead, moonshot: String?, firstParty: [String]) {
        let dataRoot = self.dataRoot
        async let accountRefresh: Error? = {
            do {
                _ = try await ChatGPTAccountModelRefresh.shared.refresh(dataRoot: dataRoot, force: true)
                return nil
            } catch {
                return error
            }
        }()
        async let openRouterRefresh = OpenRouterModelCatalog.modelsWithFreshness(dataRoot: dataRoot, refresh: true)
        async let moonshotRefresh = MoonshotModelCatalog.refreshSaved(dataRoot: dataRoot)
        async let firstPartyRefresh = FirstPartyModelDiscovery.refreshConnected(dataRoot: dataRoot)
        return await (accountRefresh, openRouterRefresh, moonshotRefresh, firstPartyRefresh)
    }
}

extension ProvidersFacade {
    public nonisolated func configureProvider(
        id: String, apiKey: String?, authMode: String, defaultModel: String? = nil, expectedRevision: String? = nil
    ) async throws {
        let provider = try await provider(id: id)
        let supportedModes = provider.auth_modes.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let requestedMode = authMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedMode = requestedMode.isEmpty ? (supportedModes.first ?? "") : requestedMode
        guard supportedModes.contains(normalizedMode) else {
            throw NSError(domain: "NativeAgentProvider", code: 400, userInfo: [
                NSLocalizedDescriptionKey: """
                    \(provider.display_name) does not support the \(normalizedMode.isEmpty ? "requested" : normalizedMode) authentication method
                    """
            ])
        }
        var config: [String: JSONValue] = ["auth_mode": .string(normalizedMode)]
        if let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            config["api_key"] = .string(key)
        }
        if let model = defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty {
            let row = provider.models.first { $0.id == model }
            if row != nil, !ModelSlot.mayHold(model, row: row, savedInSlot: provider.default_model) {
                throw NSError(domain: "NativeAgentProvider", code: 409, userInfo: [
                    NSLocalizedDescriptionKey: ModelSlot.refusal(note: provider.models_note, accountName: provider.display_name)])
            }
            config["default_model"] = .string(model)
        }
        try await routing.configureProvider(id: id, config: .object(config), expectedRevision: expectedRevision)
        if config["api_key"] != nil { fetchModelListInBackground(after: id) }
    }

    func saveChatChoice(_ request: ChatChoiceWrite) async throws -> ProviderRoutingSnapshot {
        let choice = request.choice
        guard request.edit == .selection || request.matchesEdit else {
            throw FaceActRouter.failure("chat_control_edit_invalid", "Change one Chat control at a time.")
        }
        if request.edit == .fast {
            let catalog = try await routing.checkedProviderSnapshot()
            let providers = try ProvidersFacade.connections(from: catalog)
            if let refusal = ProvidersFacade.fastChoiceRefusal(choice, providers: providers) {
                throw FaceActRouter.failure(refusal.code, refusal.message)
            }
        }
        let saved = try await routing.saveGroupSelection(group: ProviderSurfaceGroups.chat,
            providerID: request.edit == .selection ? choice.provider : nil, model: request.edit == .selection ? choice.model : nil,
            reasoningEffort: request.edit == .fast || choice.reasoningEffort.isEmpty ? nil : choice.reasoningEffort,
            serviceTier: request.edit == .reasoning ? nil : (choice.fast ? "priority" : "default"), expectedRevision: request.expectedRevision,
            expectedChatChoice: request.expectedBaseline)
        await publishCommittedRouting(saved.snapshot)
        await refreshSessionsAfterRoutingWrite()
        return saved.snapshot
    }

    public func saveSurfaceSelection(
        surface: String, model: String, reasoningEffort: String?, serviceTier: String?, providerID: String?
    ) async throws -> ProviderRoutingSnapshot {
        guard let group = ProviderSurfaceGroups.group(for: surface) else { throw ProviderRoutingError.invalidRequest }
        let result = try await routing.saveGroupSelection(
            group: group,
            providerID: providerID,
            model: model,
            reasoningEffort: reasoningEffort,
            serviceTier: serviceTier
        )
        await publishCommittedRouting(result.snapshot)
        await refreshSessionsAfterRoutingWrite()
        return result.snapshot
    }
}
