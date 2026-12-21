import SenseCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `ProvidersFace.swift` | Checked provider pages and native group, sign-in and CLI-consent acts |

extension ProvidersFacade {
    func faceRead(on pages: PartFaces) -> PartFaces.Read {
        facePages = pages
        return { [weak self] in
            guard let self else { throw PartCallError(code: "providers_closed", message: "Providers closed. Open it again.") }
            return await self.readFace()
        }
    }

    func refreshFace() {
        Task { [weak facePages] in await facePages?.refresh(page: "providers") }
    }

    @concurrent nonisolated private func readFace() async -> (face: PartFace, epoch: UInt64) {
        let epoch = UInt64(Date().timeIntervalSince1970 * 1000)
        let state = await MainActor.run {
            (settings: self.settings, error: self.settingsError, started: self.catalogRefreshStarted, probes: self.providerProbeStarts)
        }
        guard state.error == nil, let settings = state.settings else {
            let words = state.error ?? "The accounts and routing have not been read yet. Refresh Models to read them."
            return (PartFace(title: "Providers", line: words, sections: [
                .init(id: "catalog", title: "Catalog", style: .values, rows: [
                    .init(id: "models", title: "Models", detail: words,
                          value: state.started == nil ? "Unavailable" : "Refreshing…",
                          at: state.started.map { $0.formatted(.iso8601) }, tone: state.started == nil ? .attention : .live,
                          actions: [catalogAction(started: state.started)])
                ])
            ]), epoch)
        }
        let selections = faceSelections(settings)
        let options = settings.providers.filter(\.auth_status.eligible).flatMap { account in
            let split = ChatComposerModelGroup.splitsByVendor(account.offeredModels.map(\.id))
            return account.offeredModels.map { model in
                PartFace.Control.Option(id: InlineInteractionRegistry.modelOptionID(providerID: account.provider_id, modelID: model.id),
                                        label: "\(account.shownName) · \(model.name)",
                                        path: ChatComposerModelGroup.menuPath(account: account.shownName, modelID: model.id,
                                                                             name: model.name, splitByVendor: split))
            }
        }
        var accounts: [PartFace.Row] = []
        var unconnected: [PartFace.Row] = []
        for provider in settings.providers.sorted(by: {
            ($0.auth_status.eligible ? 0 : 1, $0.display_name) < ($1.auth_status.eligible ? 0 : 1, $1.display_name)
        }) {
            let signedIn = settings.oauthStatuses[provider.provider_id == "codex" ? "openai_oauth_direct" : provider.provider_id]?.isSignedIn == true
            let row = faceAccount(provider, signedIn: signedIn, started: state.probes[provider.provider_id])
            if provider.connectionRevision != "absent" || provider.auth_status.eligible || Self.holdsCredential(provider.auth_status) || signedIn {
                accounts.append(row)
            } else {
                unconnected.append(row)
            }
        }
        if settings.providers.isEmpty {
            accounts.append(.init(id: "accounts-empty", title: "No accounts listed",
                                  detail: "Refresh Models to read the account catalog.", tone: .attention))
        }
        let eligible = settings.providers.contains { $0.auth_status.eligible }
        let showGroups = !accounts.isEmpty || !settings.activeProviders.isEmpty || !settings.routing.pinnedModels.isEmpty
            || !settings.routing.unusablePicks.isEmpty || !settings.rowSet.unsupportedStoredKeys.isEmpty
            || settings.preferences.values.contains { !$0.reasoningEffort.isEmpty || $0.serviceTier != "default" }
        if let offer = settings.codexCLISessionOffer { accounts.append(faceCLIOffer(offer)) }
        if eligible, !unconnected.isEmpty {
            accounts.append(.init(id: "accounts-add", title: "Add a provider",
                                  detail: unconnected.map(\.title).joined(separator: ", "), rows: unconnected))
        } else { accounts += unconnected }
        var sections: [PartFace.Section] = [.init(id: "accounts", title: eligible || settings.providers.isEmpty ? "Accounts" : "Add a provider",
                                                  style: .list, rows: accounts)]
        if showGroups {
            sections += ProviderSurfaceGroups.all.map { faceGroup($0, settings: settings, selections: selections, options: options) }
        }
        if !settings.rowSet.unsupportedStoredKeys.isEmpty {
            sections.append(.init(id: "routing", title: "Saved routing needs repair", style: .values, rows: [
                .init(id: "routing-repair", title: "Unrecognized activities",
                      detail: settings.rowSet.unsupportedStoredKeys.joined(separator: ", ")
                        + ". Tell me in chat to reconstruct the saved routing explicitly.", tone: .attention)
            ]))
        }
        sections.append(.init(id: "catalog", title: "Catalog", style: .values, rows: [faceCatalog(settings, started: state.started)]))
        return (PartFace(title: "Providers", line: faceLine(settings, selections: selections), sections: sections), epoch)
    }

    nonisolated func faceSelections(_ settings: ProviderSettingsSnapshot) -> [String: ProviderTurnChoice] {
        faceSelections(settings.routing)
    }

    nonisolated func faceSelections(_ routing: ProviderRoutingSnapshot) -> [String: ProviderTurnChoice] {
        routing.preferences.reduce(into: [:]) { result, entry in
            guard let account = routing.activeProviders[entry.key] else { return }
            result[entry.key] = .init(provider: account, model: entry.value.model,
                                    reasoningEffort: entry.value.reasoningEffort, fast: entry.value.serviceTier == "priority")
        }
    }

    nonisolated static func fastChoiceRefusal(_ choice: ProviderTurnChoice?, providers: [ProviderInfo]) -> PartCallError? {
        let account = providers.first { $0.provider_id == choice?.provider }
        let model = account?.models.first { $0.id == choice?.model }
        guard let supportsFast = model?.supports_fast else {
            let detail = model?.controls_note ?? account?.models_note ?? "Refresh Models."
            return PartCallError(code: "fast_capabilities_unavailable",
                message: "The selected model's Fast support is unknown. \(NativeAppSecretRedactor.redactText(detail))")
        }
        guard supportsFast else {
            return PartCallError(code: "provider_fast_unavailable", message: "This account and model do not offer Fast. Refresh Models.")
        }
        return nil
    }

    nonisolated private func faceLine(_ settings: ProviderSettingsSnapshot, selections: [String: ProviderTurnChoice]) -> String {
        guard let chat = selections["chat"], !chat.model.isEmpty else { return "Chat has no readable model and account choice." }
        func words(_ pick: ProviderTurnChoice) -> String {
            let account = settings.providers.first { $0.provider_id == pick.provider }?.shownName ?? pick.provider
            let name = Self.modelsForProvider(pick.provider, providers: settings.providers).first { $0.id == pick.model }?.name
            let shown = account.replacingOccurrences(of: " \\(OAuth[^)]*\\)", with: "", options: .regularExpression)
            return "\(name.flatMap { $0.isEmpty ? nil : $0 } ?? pick.model) on \(shown)"
        }
        let overrides = [ProviderSurfaceGroups.work, ProviderSurfaceGroups.mind].compactMap { group -> String? in
            let lead = Self.leadSurface(group, selections: selections)
            let different = group.surfaces.contains { selections[$0] != chat }
            guard Self.groupHasOverride(group, explicitSurfaces: settings.routing.modelOverrideSurfaces) || different else { return nil }
            guard let pick = selections[lead] else { return "\(faceGroupTitle(group)) is unavailable" }
            let mixed = Self.groupIsMixed(group, selections: selections, explicitSurfaces: settings.routing.modelOverrideSurfaces)
            return "\(faceGroupTitle(group)) uses \(words(pick))\(mixed ? " (mixed choices)" : "")"
        }
        return "Chat thinks with \(words(chat)); " + (overrides.isEmpty ? "work and mind follow it." : overrides.joined(separator: "; ") + ".")
    }

    nonisolated private func faceGroupTitle(_ group: ProviderSurfaceGroup) -> String {
        group.id == ProviderSurfaceGroups.mind.id ? "Mind" : group.title
    }

    nonisolated private func faceGroup(_ group: ProviderSurfaceGroup, settings: ProviderSettingsSnapshot,
                           selections: [String: ProviderTurnChoice], options offered: [PartFace.Control.Option]) -> PartFace.Section {
        let lead = Self.leadSurface(group, selections: selections)
        let pick = selections[lead]
        let prefix = "providers.\(group.id)_"
        var options = offered
        let selected = pick.map { InlineInteractionRegistry.modelOptionID(providerID: $0.provider, modelID: $0.model) }
        let pickAccount = pick.flatMap { pick in settings.providers.first { $0.provider_id == pick.provider } }
        let pickRow = pick.flatMap { pick in pickAccount?.models.first { $0.id == pick.model } }
        if let pick, let selected, !options.contains(where: { $0.id == selected }) {
            let account = pickAccount?.shownName ?? pick.provider
            let label = pickRow?.offer_note.map { "\(account) · \(pickRow?.name ?? pick.model) (\($0))" } ?? "\(account) · \(pick.model) (saved; unavailable)"
            options.insert(.init(id: selected, label: label), at: 0)
        }
        let unresolvedSelection = selected.map { selected in !offered.contains { $0.id == selected } } ?? true
        let waiting = settings.providers.filter { $0.auth_status.eligible && $0.offeredModels.isEmpty }.compactMap(\.models_note)
        let emptyWords = waiting.isEmpty ? "No eligible account offers models. Connect an account or refresh Models."
            : "No models to choose yet: " + waiting.joined(separator: " ")
        func choose(_ setting: String) -> PartFace.Call {
            .init("provider.choose", ["group": .string(group.id), "setting": .string(setting)])
        }
        var rows: [PartFace.Row] = [
            .init(id: prefix + "model", title: "Model", detail: offered.isEmpty ? emptyWords : nil,
                  value: offered.isEmpty ? pick?.model : nil, tone: offered.isEmpty || unresolvedSelection ? .attention : nil,
                  control: offered.isEmpty ? nil : .choice(options, selected: selected, call: choose("model")))
        ]
        if let pick {
            let model = Self.modelsForProvider(pick.provider, providers: settings.providers).first { $0.id == pick.model }
            if let model, model.reasoningCapabilitiesKnown {
                if !model.supportedReasoningEfforts.isEmpty {
                    let efforts = Self.reasoningOptions(from: settings.catalog, providers: settings.providers,
                                                       providerID: pick.provider, model: pick.model)
                    var choices = efforts.map { PartFace.Control.Option(id: $0.id, label: $0.label) }
                    let unresolved = !model.supportedReasoningEfforts.contains(pick.reasoningEffort)
                    if unresolved { choices.insert(.init(id: pick.reasoningEffort, label: "Saved: \(pick.reasoningEffort) (unavailable)"), at: 0) }
                    rows.append(.init(id: prefix + "thinking", title: "Thinking",
                        tone: unresolved ? .attention : nil, control: .choice(choices, selected: pick.reasoningEffort, call: choose("thinking"))))
                }
            } else {
                rows.append(.init(id: prefix + "capabilities", title: "Thinking choices unavailable",
                    detail: "Refresh Models to read \(pick.model)'s capabilities on \(pickAccount?.shownName ?? pick.provider).", tone: .attention))
            }
            if model?.supportsFast == true {
                rows.append(.init(id: prefix + "fast", title: "Fast", control: .toggle(pick.fast, call: choose("fast"))))
            }
        }
        if group.id != ProviderSurfaceGroups.chat.id {
            let followsChat = !Self.groupHasOverride(group, explicitSurfaces: settings.routing.modelOverrideSurfaces)
            rows.append(.init(id: prefix + "use_chat", title: "Same as Chat",
                detail: followsChat ? "On: this group uses Chat’s model and settings." : "Off: this group keeps its own model and settings.",
                control: .toggle(followsChat, call: choose("use_chat"))))
        }
        for surface in group.surfaces {
            let problem: String?
            if let saved = settings.routing.unusablePicks[surface] { problem = saved }
            else if settings.unavailableModels[surface] == true {
                problem = "\(selections[surface]?.model ?? "The saved model") is no longer offered. Choose a current model above."
            }
            else if let pick = selections[surface],
                    settings.providers.first(where: { $0.provider_id == pick.provider })?.auth_status.eligible != true {
                let name = settings.providers.first { $0.provider_id == pick.provider }?.shownName ?? pick.provider
                problem = "\(name)'s account is unavailable. Reconnect it under Accounts or Add a provider."
            } else if selections[surface] == nil { problem = "This activity's model and account are unavailable. Choose them above." }
            else { problem = nil }
            if let problem {
                rows.append(.init(id: prefix + "issue:" + surface,
                    title: group.members.first { $0.surface == surface }?.label ?? surface, detail: problem, tone: .attention))
            }
        }
        let mixed = Self.groupIsMixed(group, selections: selections, explicitSurfaces: settings.routing.modelOverrideSurfaces)
        return .init(id: group.id, title: faceGroupTitle(group), style: .values,
            footer: group.caption + (mixed ? ". Mixed choices; choosing here sets every activity in this group." : ""), rows: rows)
    }

    nonisolated private func faceAccount(_ provider: ProviderInfo, signedIn: Bool, started: Date?) -> PartFace.Row {
        let status = provider.auth_status
        let saved = Self.holdsCredential(status)
        let setup = saved || signedIn || provider.connectionRevision.map { $0 != "absent" } ?? false
        let (word, tone): (String?, PartFace.Tone?) = switch status.state {
        case "ready": ("Ready", nil)
        case "saved": ("Not checked", nil)
        case "failed": ("Check failed", .attention)
        case "rejected": ("Rejected", .failed)
        case "unavailable": ("Can't read", .failed)
        case "needs_install": (setup ? "Not connected" : nil, .attention)
        default: (setup ? "Not connected" : nil, setup ? .attention : nil)
        }
        let account: [String: PartFace.Value] = ["provider": .string(provider.provider_id)]
        let kind: String? = switch (provider.auth_modes.contains("api_key"), provider.auth_modes.contains("oauth")) {
        case (true, false): "API key"
        case (false, true): "Sign-in"
        case (true, true): "API key or sign-in"
        case (false, false): nil
        }
        var actions: [PartFace.Action] = []
        if kind != nil, !status.eligible || setup && !saved {
            actions.append(.init(id: "provider.sign_in", label: provider.auth_modes.contains("api_key") ? "Add key" : "Sign in",
                                 role: saved || status.eligible ? nil : .primary, doors: ["mac"], call: .init("provider.sign_in", account)))
        }
        if saved { actions.append(.init(id: "provider.test", label: "Test the connection", call: .init("provider.test", account))) }
        if setup, saved || kind != nil {
            actions.append(.init(id: "provider.disconnect", label: "Disconnect", role: .destructive, call: .init("provider.disconnect", account),
                                 aside: true))
        }
        let says: [String?] = [tone == nil ? kind : status.detail, saved ? provider.models_note : nil]
        return .init(id: provider.provider_id, title: provider.shownName,
                     detail: says.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                     value: started == nil ? word : "Checking…", at: started.map { $0.formatted(.iso8601) },
                     tone: started == nil ? tone : .live, actions: actions.isEmpty ? nil : actions)
    }

    nonisolated private static func holdsCredential(_ status: ProviderAuthStatus) -> Bool {
        ["ready", "saved", "failed", "rejected", "unavailable"].contains(status.state)
    }

    nonisolated private func faceCLIOffer(_ offer: CodexCLISessionOffer) -> PartFace.Row {
        switch offer {
        case .available(let email, let alreadyDeclined):
            var actions: [PartFace.Action] = [.init(id: "codex.use_session", label: "Use it", call: Self.codexAnswer("use"))]
            if !alreadyDeclined { actions.append(.init(id: "codex.ignore_session", label: "Ignore", call: Self.codexAnswer("ignore"))) }
            return .init(id: "codex-cli-session", title: "Codex CLI sign-in",
                         detail: email.map { "\($0), found on this Mac" } ?? "Found on this Mac",
                         value: alreadyDeclined ? "Ignored" : nil, actions: actions)
        case .unavailable(let reason):
            return .init(id: "codex-cli-session", title: "Codex CLI sign-in", detail: reason, value: "Needs repair", tone: .attention,
                         actions: [.init(id: "codex.repair_consent", label: "Back up and reset consent", role: .destructive,
                                         call: Self.codexAnswer("repair"))])
        }
    }

    nonisolated private static func codexAnswer(_ answer: String) -> PartFace.Call { .init("provider.codex_session", ["answer": .string(answer)]) }

    nonisolated func faceCatalog(_ settings: ProviderSettingsSnapshot, started: Date?) -> PartFace.Row {
        let freshness = (settings.catalog?.catalogFreshness).flatMap(ModelCatalogFreshness.init(rawValue:))
        let word: String
        switch freshness {
        case .live: word = "Fresh"
        case .cached: word = "Fetched"
        case .liveIncomplete: word = "Refreshed; may be partial"
        case .staleAfterFailedRefresh: word = "Refresh failed; last known list"
        case .unavailable, .none: word = "Unavailable"
        }
        let attention = settings.catalogError != nil || freshness == nil || freshness == .unavailable || freshness == .staleAfterFailedRefresh
        return .init(id: "models", title: "Models", detail: settings.catalogError ?? settings.catalog?.catalogNote,
            value: started == nil ? word : "Refreshing…", at: started.map { $0.formatted(.iso8601) } ?? settings.catalog?.updatedAt,
            tone: started != nil ? .live : attention ? .attention : .quiet,
            actions: [catalogAction(started: started)])
    }

    nonisolated private func catalogAction(started: Date?) -> PartFace.Action {
        if started != nil {
            return .init(id: "provider.cancel_refresh", label: "Cancel", call: .init("provider.cancel_refresh"))
        }
        return .init(id: "provider.refresh", label: "Refresh", call: .init("provider.refresh"))
    }
}

extension NativeAgentEngine {
    @MainActor
    func chooseProviderFace(group id: String, setting field: String, value: JSONValue?,
                            thinking: String?, fast: JSONValue?) async throws -> HostVerbEffect {
        try await providersVerb { settings in
            guard field == "model" || (thinking == nil && fast == nil) else {
                throw PartCallError(code: "provider_choice_incomplete",
                    message: "thinking and fast ride with setting model, in one choice. Set \(field) alone, or pass model with them.")
            }
            let save = try providersFaceChoice(group: id, field: field, value: value, thinking: thinking, fast: fast, settings: settings)
            return { [self] in
                let committed = try await save()
                let selections = providers.faceSelections(committed.snapshot)
                guard let pick = selections[ProvidersFacade.leadSurface(committed.group, selections: selections)] else {
                    return "\(committed.group.title) saved; its choice reads back unavailable. Read Providers."
                }
                let account = settings.providers.first { $0.provider_id == pick.provider }?.display_name ?? pick.provider
                return "\(committed.group.title) now uses \(pick.model) on \(account), thinking "
                    + "\(pick.reasoningEffort.isEmpty ? "default" : pick.reasoningEffort), Fast \(pick.fast ? "on" : "off")."
            }
        }
    }

    @MainActor
    public func signInProviderFace(_ provider: String, renderer: UUID? = nil) async throws -> String? {
        try await providerSignIn(provider, renderer: renderer)()
    }

    @MainActor
    func providerSignIn(_ provider: String, renderer: UUID?) async throws -> HostVerbEffect {
        try await providersVerb { settings in
            guard let account = settings.providers.first(where: { $0.provider_id == provider }) else {
                let ids = settings.providers.map(\.provider_id)
                let named = provider.isEmpty ? "Pass provider" : "No account called \(provider) is listed"
                throw PartCallError(code: "provider_row_unavailable", message: named
                    + (ids.isEmpty ? "; no account is listed. Refresh Models." : ". The accounts listed are: \(ids.joined(separator: ", "))."))
            }
            guard account.auth_modes.contains("api_key") || account.auth_modes.contains("oauth") else {
                throw PartCallError(code: "provider_sign_in_unavailable", message: "Refresh Models for this account's current actions.")
            }
            let opened = "Opened protected entry for \(account.display_name) on the Mac. The connection is ready only after verification."
            if let renderer {
                return { [self] in
                    let reply = try await faceActs.call(.showProviderSetup(provider: provider, operation: UUID()), renderer: renderer)
                    switch reply {
                    case .acknowledged: break
                    case .failed(let issue), .refused(let issue): throw issue
                    case .cancelled: throw CancellationError()
                    default: throw FaceWireError.invalidFeedOrder
                    }
                    return opened
                }
            }
            guard let show = ports.connectorStatus.showProviderSetup else {
                throw PartCallError(code: "mac_required", message: "Open this account's protected entry on the Mac.")
            }
            return { [self] in
                try await show(account, dataRoot)
                return opened
            }
        }
    }

    @MainActor
    func answerCodexSession(_ answer: String) async throws -> HostVerbEffect {
        try await providersVerb { settings in try codexOfferAction(answer, settings: settings) }
    }

    @MainActor
    private func providersVerb(_ body: (ProviderSettingsSnapshot) async throws -> HostVerbEffect) async throws -> HostVerbEffect {
        let effect: HostVerbEffect
        do {
            guard providers.settingsError == nil, let settings = providers.settings else {
                throw PartCallError(code: "providers_unavailable",
                    message: providers.settingsError ?? "Providers have not been read. Refresh Models before changing a choice.")
            }
            effect = try await body(settings)
        } catch { throw Self.providersFailure(error) }
        return {
            do { return try await effect() } catch { throw Self.providersFailure(error) }
        }
    }

    private static func providersFailure(_ error: Error) -> Error {
        if error is PartCallError { return error }
        return PartCallError(code: "provider_action_failed", message: NativeAppSecretRedactor.redactText(error.localizedDescription))
    }

    @MainActor
    private func providersFaceChoice(group id: String, field: String, value: JSONValue?, thinking: String?, fast: JSONValue?,
                                     settings: ProviderSettingsSnapshot)
        throws -> @MainActor () async throws -> (group: ProviderSurfaceGroup, snapshot: ProviderRoutingSnapshot) {
        guard let group = ProviderSurfaceGroups.all.first(where: { $0.id == id }) else {
            throw PartCallError(code: "provider_setting_unavailable",
                message: "Providers has no group \(id). Its groups are \(ProviderSurfaceGroups.all.map(\.id).joined(separator: ", ")).")
        }
        guard let value, value != .null else {
            throw PartCallError(code: "provider_value_missing", message: "Choose a value before saving this setting.")
        }
        switch field {
        case "model":
            let asked = value.stringValue
            let option = asked.flatMap(InlineInteractionRegistry.splitModelOptionID)
            let lead = ProvidersFacade.leadSurface(group, selections: providers.faceSelections(settings))
            guard let modelID = option?.modelID ?? asked,
                  let providerID = option?.providerID ?? settings.activeProviders[lead],
                  let account = settings.providers.first(where: { $0.provider_id == providerID && $0.auth_status.eligible }),
                  let model = account.models.first(where: { $0.id == modelID }) else {
                throw PartCallError(code: "provider_model_unavailable", message: "That account and model are no longer offered. Refresh Models.")
            }
            let held = group.surfaces.lazy.compactMap { settings.activeProviders[$0] == account.provider_id ? settings.preferences[$0]?.model : nil }.first
            guard ModelSlot.mayHold(model.id, row: model, savedInSlot: held) else {
                throw PartCallError(code: "provider_model_unavailable",
                                    message: ModelSlot.refusal(note: account.models_note, accountName: account.display_name))
            }
            let defaultEffort = model.default_reasoning_effort ?? ""
            guard let efforts = model.supported_reasoning_efforts,
                  efforts.isEmpty || efforts.contains(defaultEffort) || thinking.map({ efforts.contains($0) }) == true else {
                throw PartCallError(code: "provider_controls_unavailable",
                    message: "\(model.name)'s thinking default is unavailable. Refresh Models before choosing it.")
            }
            let effort: String
            if let thinking {
                guard efforts.contains(thinking) else {
                    throw PartCallError(code: "provider_thinking_unavailable", message: efforts.isEmpty
                        ? "\(model.name) on \(account.display_name) offers no thinking levels; leave thinking out."
                        : "\(model.name) on \(account.display_name) takes thinking \(efforts.joined(separator: ", ")).")
                }
                effort = thinking
            } else {
                effort = account.provider_id == "openrouter" && efforts.isEmpty ? "default" : defaultEffort
            }
            var tier = "default"
            if let fast {
                if try providersFaceToggle(fast) {
                    guard model.supports_fast == true else {
                        throw PartCallError(code: "provider_fast_unavailable",
                            message: "\(model.name) on \(account.display_name) does not offer Fast; leave fast out or pass false.")
                    }
                    tier = "priority"
                }
            }
            let explicit = thinking != nil || fast != nil
            return { [self] in
                try await (group, saveProviderGroupSelection(group: group, providerID: account.provider_id, model: model.id,
                                                             reasoningEffort: effort, serviceTier: tier, explicitControls: explicit).snapshot)
            }
        case "thinking":
            let selections = providers.faceSelections(settings)
            let lead = ProvidersFacade.leadSurface(group, selections: selections)
            guard let effort = value.stringValue, let pick = selections[lead],
                  let model = ProvidersFacade.modelsForProvider(pick.provider, providers: settings.providers).first(where: { $0.id == pick.model }),
                  model.reasoningCapabilitiesKnown else {
                throw PartCallError(code: "provider_thinking_unavailable", message: "That thinking level is no longer offered. Refresh Models.")
            }
            guard model.supportedReasoningEfforts.contains(effort) else {
                throw PartCallError(code: "provider_thinking_unavailable", message: model.supportedReasoningEfforts.isEmpty
                    ? "\(model.id) takes no thinking level here."
                    : "\(model.id) does not take that thinking level here. Choose one of: " + model.supportedReasoningEfforts.joined(separator: ", ") + ".")
            }
            return { [self] in try await (group, saveProviderGroupSelection(group: group, reasoningEffort: effort).snapshot) }
        case "fast":
            let on = try providersFaceToggle(value)
            let selections = providers.faceSelections(settings)
            let lead = ProvidersFacade.leadSurface(group, selections: selections)
            if let refusal = ProvidersFacade.fastChoiceRefusal(selections[lead], providers: settings.providers) {
                throw refusal
            }
            return { [self] in try await (group, saveProviderGroupSelection(group: group, serviceTier: on ? "priority" : "default").snapshot) }
        case "use_chat":
            guard group.id != ProviderSurfaceGroups.chat.id else {
                throw PartCallError(code: "provider_chat_root", message: "Chat is the root choice and cannot follow itself.")
            }
            if try providersFaceToggle(value) {
                return { [self] in try await (group, saveProviderGroupSelection(group: group, clearOverride: true).snapshot) }
            }
            guard let chat = providers.faceSelections(settings)["chat"], settings.routing.unusablePicks["chat"] == nil else {
                throw PartCallError(code: "provider_chat_unavailable", message: "Choose a usable Chat model before pinning it to this group.")
            }
            return { [self] in
                try await (group, saveProviderGroupSelection(group: group, providerID: chat.provider, model: chat.model,
                    reasoningEffort: chat.reasoningEffort, serviceTier: chat.fast ? "priority" : "default").snapshot)
            }
        default: throw PartCallError(code: "provider_setting_unavailable",
            message: "A Providers group has no setting \(field). Each group takes model, thinking, fast or use_chat.")
        }
    }

    private func providersFaceToggle(_ value: JSONValue) throws -> Bool {
        guard let on = value.boolValue else { throw PartCallError(code: "provider_toggle_invalid", message: "This switch takes on or off.") }
        return on
    }

    @MainActor
    private func codexOfferAction(_ answer: String, settings: ProviderSettingsSnapshot) throws -> HostVerbEffect {
        guard let offer = settings.codexCLISessionOffer else {
            throw PartCallError(code: "codex_offer_unavailable", message: "No Codex CLI sign-in offer is available. Refresh Models.")
        }
        switch (offer, answer) {
        case (.available, "use"):
            return { [self] in
                var failure: String?
                let saved = await providers.acceptCodexCLISession { error, _ in failure = error.localizedDescription }
                guard saved else {
                    throw PartCallError(code: "codex_consent_failed", message: "The consent decision could not be saved. Check the data folder.")
                }
                if let failure { throw PartCallError(code: "codex_adoption_failed", message: failure) }
                _ = await providers.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
                return "Codex CLI session consent saved. Accounts shows its checked connection state."
            }
        case (.available(_, false), "ignore"):
            return { [self] in
                guard await NativeOAuthFlow.recordCodexCLISessionDecision(allow: false, source: "providers_offer", dataRoot: dataRoot) else {
                    throw PartCallError(code: "codex_consent_failed", message: "The consent decision could not be saved. Check the data folder.")
                }
                _ = await providers.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
                return "Codex CLI sign-in offer ignored."
            }
        case (.unavailable, "repair"):
            return { [self] in
                let backup = try await NativeOAuthFlow.repairCodexCLISessionConsent(dataRoot: dataRoot)
                _ = await providers.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
                return "Unreadable consent backed up as \(backup.lastPathComponent). Choose Use it or Ignore again."
            }
        default: throw PartCallError(code: "codex_action_unavailable", message: "Refresh Models for this offer's current actions.")
        }
    }
}
