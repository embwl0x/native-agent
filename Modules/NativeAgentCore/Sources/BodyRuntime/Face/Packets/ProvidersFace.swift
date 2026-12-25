import SenseCore
import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
// Blueprint: | `ProvidersFace.swift` | Providers' one part: accounts and their dated usage first, the model groups (each distinct problem, and what a held account waits on, said once, on Model), every account in name order whatever its state, the model list (with its refresh and Cancel when the accounts cannot be read); and native group, sign-in and CLI-consent acts |

extension ProvidersFacade {
    nonisolated static let telegramNotice = "providers.telegramUsesChat"

    func facePart(on pages: PartFaces) -> PartFaces.PagePart {
        facePages = pages
        return .init("models", "Models", in: "models", nil, notifications: [PlanUse.DidChange.name], renew: { [weak self] in
            _ = await self?.refreshSettings(refreshCatalog: true) { error, _ in error.localizedDescription }
        }) { [weak self] in
            guard let self else { throw PartCallError(code: "providers_closed", message: "Providers closed. Open it again.") }
            return try await self.faceSections()
        }
    }

    func refreshFace() {
        Task { [weak facePages] in await facePages?.changed(page: "providers") }
    }

    @concurrent nonisolated private func faceSections() async throws -> [PartFace.Section] {
        let state = await MainActor.run {
            (settings: self.settings, error: self.settingsError, started: self.catalogRefreshStarted, probes: self.providerProbeStarts)
        }
        guard state.error == nil, let settings = state.settings else {
            guard state.error != nil || state.started != nil else { throw PartFaces.StillReading() }
            return [.init(id: "catalog", rows: [.init(id: "models", title: "Models",
                detail: state.error.map { "I couldn't read the accounts and routing. " + $0 }, value: state.started == nil ? nil : "Refreshing…",
                at: state.started.map { $0.formatted(.iso8601) }, tone: state.error == nil ? .live : .failed,
                actions: [catalogAction(started: state.started), PartFaces.tryAgain("models", beside: true)])])]
        }
        let selections = faceSelections(settings)
        let eligible = settings.providers.filter(\.auth_status.eligible)
        let options = eligible.flatMap { $0.modelOptions(groupByAccount: true) }
        let plans = PlanUse.standing(at: dataRoot)
        let together = settings.providers.contains { $0.provider_id == "openai_oauth_direct" }
        let cli = together ? settings.providers.first { $0.provider_id == "codex" } : nil
        let listed = settings.providers.filter { $0.provider_id != cli?.provider_id }.sorted {
            let order = $0.shownName.localizedCaseInsensitiveCompare($1.shownName)
            return order == .orderedSame ? $0.provider_id < $1.provider_id : order == .orderedAscending
        }
        var accounts = listed.flatMap { provider -> [PartFace.Row] in
            let id = provider.provider_id
            let signedIn = settings.oauthStatuses[ProviderInfo.accountRoute(id)]?.isSignedIn == true
            var row: PartFace.Row = faceAccount(provider, signedIn: signedIn, started: state.probes[id])
            var credits: PartFace.Row?
            if let plan = plans.first(where: { $0.provider == id }) {
                let said: [String] = [plan.words, row.detail ?? ""].filter { !$0.isEmpty }
                row.detail = said.joined(separator: "\n")
                if let balance = plan.balance {
                    credits = .init(id: "plan.balance." + id, title: provider.shownName + " · Credits and resets", detail: balance)
                }
            } else if provider.auth_status.eligible {
                let unknown = PlanUse.readable.contains(id) ? "I don’t have a usage reading yet." : "I can’t see the remaining allowance."
                row.detail = [unknown, row.detail].compactMap { $0 }.joined(separator: "\n")
            }
            if id == "openai_oauth_direct", let cli {
                var route: PartFace.Row = faceAccount(cli, signedIn: signedIn, started: state.probes["codex"])
                route.title = "Codex CLI · same account"
                route.actions = route.actions?.filter { $0.id == "provider.test" }
                row.rows = [route]
            }
            return [row, credits].compactMap { $0 }
        }
        let told: [PartFace.Row] = accounts.flatMap { $0.descendants }.filter { (row: PartFace.Row) in row.tone == .attention || row.tone == .failed }
        let flagged: Set<String> = Set(told.map { $0.id })
        if accounts.isEmpty {
            accounts.append(.init(id: "accounts-empty", title: "No accounts listed", detail: "Refresh the model list to read them.", tone: .quiet))
        }
        if let offer = settings.codexCLISessionOffer { accounts.append(faceCLIOffer(offer)) }
        let labels = Self.effortLabels(settings.catalog)
        var sections: [PartFace.Section] = ProviderSurfaceGroups.all.map {
            faceGroup($0, settings: settings, selections: selections, options: options, flagged: flagged, eligible: eligible, labels: labels)
        }
        sections.insert(.init(id: "accounts", title: "Accounts", style: .list, rows: accounts), at: 0)
        if !settings.rowSet.unsupportedStoredKeys.isEmpty {
            sections.append(.init(id: "routing", title: "Saved routing", style: .values, rows: [
                .init(id: "routing-repair", title: "Unrecognized activities",
                      detail: settings.rowSet.unsupportedStoredKeys.joined(separator: ", ")
                        + ". Tell me in chat to reconstruct the saved routing explicitly.", tone: .attention)
            ]))
        }
        return sections + [.init(id: "catalog", title: "Model list", style: .values, rows: [faceCatalog(settings, started: state.started)])]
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

    nonisolated private func faceGroupTitle(_ group: ProviderSurfaceGroup) -> String {
        group.id == ProviderSurfaceGroups.mind.id ? "Mind" : group.title
    }

    nonisolated private func faceGroup(_ group: ProviderSurfaceGroup, settings: ProviderSettingsSnapshot,
                           selections: [String: ProviderTurnChoice], options offered: [PartFace.Control.Option],
                           flagged: Set<String>, eligible: [ProviderInfo], labels: [String: ReasoningEffortOption]) -> PartFace.Section {
        let lead = Self.leadSurface(group, selections: selections)
        let pick = selections[lead]
        let prefix = "providers.\(group.id)_"
        var options = offered
        let selected = pick.map { InlineInteractionRegistry.modelOptionID(providerID: $0.provider, modelID: $0.model) }
        let pickAccount = pick.flatMap { pick in settings.providers.first { $0.provider_id == pick.provider } }
        let pickRow = pick.flatMap { pick in pickAccount?.models.first { $0.id == pick.model } }
        let unresolvedSelection = selected.map { selected in !offered.contains { $0.id == selected } } ?? true
        if let pick, let selected, unresolvedSelection {
            let account = pickAccount?.shownName ?? pick.provider
            let label = pickRow?.offer_note.map { "\(account) · \(pickRow?.name ?? pick.model) (\($0))" } ?? "\(account) · \(pick.model) (saved; unavailable)"
            options.insert(.init(id: selected, label: label), at: 0)
        }
        let holds = ProviderHolds.at(dataRoot)
        var problems: [(words: String, labels: [String], account: String?, waits: Bool)] = []
        for surface in group.surfaces {
            let problem: (words: String, account: String?, waits: Bool)?
            if let saved = settings.routing.unusablePicks[surface] { problem = (saved, nil, false) }
            else if settings.unavailableModels[surface] == true {
                problem = ("\(selections[surface]?.model ?? "The saved model") is no longer offered. Choose a current one.", nil, false)
            }
            else if let pick = selections[surface], let hold = holds.holding(provider: pick.provider, model: pick.model) {
                let account = settings.providers.first { $0.provider_id == pick.provider && !$0.auth_status.eligible }
                problem = (hold.why(model: pick.model), account?.provider_id, hold.waitsOnProvider)
            } else if let pick = selections[surface], !eligible.contains(where: { $0.provider_id == pick.provider }) {
                let account = settings.providers.first { $0.provider_id == pick.provider }
                problem = ("\(account?.shownName ?? pick.provider)'s account can't be used.", account?.provider_id, false)
            } else if selections[surface] == nil { problem = ("No readable model and account. Choose one.", nil, false) }
            else { problem = nil }
            guard let problem else { continue }
            let label = group.members.first { $0.surface == surface }?.label ?? surface
            if let same = problems.firstIndex(where: { $0.words == problem.words }) { problems[same].labels.append(label) }
            else { problems.append((problem.words, [label], problem.account, problem.waits)) }
        }
        func account(_ id: String?) -> [PartFace.Action]? {
            id.map { [.init(id: "account", label: "Go to its account", role: .primary, open: "page:providers/" + $0)] }
        }
        func tone(_ id: String?, waits: Bool = false) -> PartFace.Tone? {
            waits || id.map(flagged.contains) == true || eligible.isEmpty ? nil : .attention
        }
        func choose(_ setting: String) -> PartFace.Call {
            .init("provider.choose", ["group": .string(group.id), "setting": .string(setting)])
        }
        let first = problems.first
        let issue = first.map { problem in
            problem.labels.count == group.surfaces.count ? problem.words : problem.labels.joined(separator: ", ") + " · " + problem.words
        }
        let ownChoice = group == ProviderSurfaceGroups.chat || Self.groupHasOverride(group, explicitSurfaces: settings.routing.modelOverrideSurfaces)
        var detail = issue ?? (ownChoice ? pickRow?.listedRates : nil)
        if offered.isEmpty {
            let waiting = eligible.compactMap(\.models_note)
            let emptyWords = waiting.isEmpty ? "No connected account offers models. Connect one under Accounts."
                : "No models to choose yet: " + waiting.joined(separator: " ")
            detail = [issue, emptyWords].compactMap { $0 }.joined(separator: " ")
        }
        var rows: [PartFace.Row] = [
            .init(id: prefix + "model", title: "Model", detail: detail,
                  value: offered.isEmpty ? pick?.model : nil,
                  tone: offered.isEmpty || unresolvedSelection || first != nil ? tone(first?.account, waits: first?.waits == true && !unresolvedSelection) : nil, actions: account(first?.account),
                  control: offered.isEmpty ? nil : .choice(options, selected: selected, call: choose("model")))
        ]
        if group == ProviderSurfaceGroups.chat, settings.routing.telegramPinDiffers == true,
           !UserDefaults.standard.bool(forKey: Self.telegramNotice) {
            rows.append(.init(id: Self.telegramNotice, title: "Telegram uses Chat",
                detail: "I kept your Chat choice. The different choice saved for Telegram no longer applies.", tone: .quiet))
        }
        if let pick {
            if let supported = pickRow?.supported_reasoning_efforts {
                if !supported.isEmpty {
                    let efforts = Self.reasoningOptions(supported, labels: labels)
                    var choices = efforts.map { PartFace.Control.Option(id: $0.id, label: $0.label) }
                    let unresolved = !supported.contains(pick.reasoningEffort)
                    if unresolved { choices.insert(.init(id: pick.reasoningEffort, label: "Saved: \(pick.reasoningEffort) (unavailable)"), at: 0) }
                    rows.append(.init(id: prefix + "thinking", title: "Thinking",
                        tone: unresolved ? .attention : nil, control: .choice(choices, selected: pick.reasoningEffort, call: choose("thinking"))))
                }
            } else {
                rows.append(.init(id: prefix + "capabilities", title: "Thinking choices unavailable",
                    detail: "Refresh the model list to read \(pick.model)'s on \(pickAccount?.shownName ?? pick.provider).", tone: .quiet))
            }
            if pickRow?.supports_fast == true {
                rows.append(.init(id: prefix + "fast", title: "Fast", control: .toggle(pick.fast, call: choose("fast"))))
            }
        }
        if group.id != ProviderSurfaceGroups.chat.id {
            rows.append(.init(id: prefix + "use_chat", title: "Same as Chat",
                                control: .toggle(!ownChoice, call: choose("use_chat"))))
        }
        rows += problems.dropFirst().map { problem in
            PartFace.Row(id: prefix + "issue:" + problem.labels[0], title: problem.labels.joined(separator: ", "), detail: problem.words,
                  tone: tone(problem.account, waits: problem.waits), actions: account(problem.account))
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
        case "saved": (nil, nil)
        case "failed": ("Check failed", .attention)
        case "rejected": ("Rejected", .failed)
        case "unavailable": ("Can't read", .failed)
        case "needs_install": ("Not installed", .attention)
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
        let says: [String?] = [tone == nil ? (saved ? kind : nil) : status.detail, saved ? provider.models_note : nil]
        let words = says.compactMap { $0 }.filter { !$0.isEmpty }
        return .init(id: provider.provider_id, title: provider.shownName,
                     detail: words.isEmpty ? nil : words.joined(separator: " · "),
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
        let word: String?
        switch freshness {
        case .live, .cached: word = nil
        case .liveIncomplete: word = "Some may be missing"
        case .staleAfterFailedRefresh: word = "Couldn't refresh; this is the last list I got"
        case .unavailable, .none: word = "Can't read"
        }
        let attention = settings.catalogError != nil || freshness == nil || freshness == .unavailable || freshness == .staleAfterFailedRefresh
        return .init(id: "models", title: "Models I can choose from", detail: settings.catalogError ?? settings.catalog?.catalogNote,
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
                  let account = settings.providers.first(where: { $0.provider_id == pick.provider }),
                  let model = account.models.first(where: { $0.id == pick.model }),
                  let supported = model.supported_reasoning_efforts else {
                throw PartCallError(code: "provider_thinking_unavailable", message: "That thinking level is no longer offered. Refresh Models.")
            }
            guard supported.contains(effort) else {
                throw PartCallError(code: "provider_thinking_unavailable", message: supported.isEmpty
                    ? "\(model.id) takes no thinking level here."
                    : "\(model.id) does not take that thinking level here. Choose one of: " + supported.joined(separator: ", ") + ".")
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

extension PartFaces {
    func finishProviderNotice() async {
        let key = ProvidersFacade.telegramNotice
        guard !seen("providers"), snapshots["providers"]?.drawnFace?.allRows.contains(where: { $0.id == key }) == true else { return }
        UserDefaults.standard.set(true, forKey: key)
        await refresh(page: "providers", part: "models")
    }
}
