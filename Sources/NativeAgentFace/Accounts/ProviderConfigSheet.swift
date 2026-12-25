import AppKit
import SwiftUI
import NativeAgentShared
import Foundation
// Blueprint: | `ProviderConfigSheet.swift` | One setup sheet for every account, filled by its `ProviderSetupWords`: one sentence, the one field or Sign in button, the Chat model choice, other ways in and the account's care folded away, and one primary action at the bottom trailing edge that becomes Done once connected; the sheet hugs what it shows and scrolls above its buttons when space runs out; protected drafts and committed account readbacks |

struct ProviderConfigSheet: View {
    let providerID: String
    let onDone: () -> Void

    @Environment(AppModel.self) private var appModel

    var body: some View {
        ProtectedFaceEntry(name: appModel.accountName(providerID), cancel: onDone) { entry }
    }

    @ViewBuilder
    private var entry: some View {
        if let provider = appModel.providerAccount(providerID) {
            ProviderConfigEditor(provider: provider, onDone: onDone).id(provider.provider_id)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ShellSheetHeader(title: nil, onDone: onDone)
                NativeEmptyState(title: "Account unavailable", detail: appModel.providerSettingsIssue
                    ?? "I haven't read this account yet. Check again before editing it.",
                    action: ShellStateAction(title: "Check again") { Task { await appModel.loadProvidersForChat() } })
            }
            .shellSheetFrame(.setup)
        }
    }
}

private struct ProviderConfigEditor: View {
    let provider: ProviderInfo
    let onDone: () -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.pageSheetRoom) private var room
    @State private var baseline: ProviderInfo
    @State private var session = FacePageSession()
    @State private var tokenSession = FacePageSession()
    @State private var form = FaceProtectedFormHandle()
    @State private var token = FaceProtectedFormHandle()
    private var flow: OAuthSignInFlow? {
        ProviderSetupWords.signInProvider(for: provider.provider_id).map { appModel.signInFlow(for: $0) }
    }
    @State private var chosenMode: String?
    @State private var usesToken = false
    @State private var askingMode: String?
    @State private var showsModel = false
    @State private var showsOtherWays = false
    @State private var showsCare = false
    @State private var confirmingRemove = false
    @State private var copied = false
    @State private var lastConnect: String?
    @State private var staleNote: String?
    private let key = "provider.connection"

    init(provider: ProviderInfo, onDone: @escaping () -> Void) {
        self.provider = provider; self.onDone = onDone
        _baseline = State(initialValue: provider)
    }

    private var modes: ProviderAuthModePicker {
        .init(advertisedModes: baseline.auth_modes, savedMode: baseline.auth_mode)
    }
    private var savedMode: String? {
        let supported = modes.supportedModes
        if modes.canSave { return modes.selectedMode }
        return supported.contains("api_key") ? "api_key" : supported.first
    }
    private var mode: String? {
        if let chosenMode, modes.supportedModes.contains(chosenMode) { return chosenMode }
        return savedMode
    }
    private var modePending: Bool { mode != savedMode }
    private var words: ProviderSetupWords { .of(provider.provider_id, mode: mode, supported: modes.supportedModes, token: usesToken) }
    private var savedWords: ProviderSetupWords { .of(provider.provider_id, mode: savedMode, supported: modes.supportedModes) }
    private var entryIssue: String? {
        if modes.supportedModes.isEmpty { return "This account offers no way to connect. Read it again." }
        if baseline.connectionRevision == nil { return "I haven't read this account's saved setup yet. Read it again before saving." }
        return nil
    }
    private var holdsCredential: Bool {
        ["ready", "saved", "failed", "rejected", "unavailable"].contains(provider.auth_status.state)
    }
    private var hasSavedSetup: Bool {
        holdsCredential || signedIn || (provider.connectionRevision.map { $0 != "absent" } ?? false)
    }
    private var signedIn: Bool {
        guard let flow else { return false }
        return OAuthSignInPresentation.status(of: flow.provider, in: appModel)?.isSignedIn == true
    }
    private var connected: Bool {
        guard provider.auth_status.eligible, !modePending else { return false }
        switch words.way {
        case .signIn: return signedIn
        case .savedSignIn: return baseline.auth_mode == "oauth"
        case .key, .setupToken: return true
        }
    }
    private var typed: Bool { form.holdsEntry || token.holdsEntry }
    private var writing: Bool {
        [session.operation(for: key), tokenSession.operation(for: "anthropic.setup")].contains { operation in
            guard let operation else { return false }
            return operation.outcome == nil || operation.checking || operation.outcome?.unresolved == true
        }
    }
    private var busy: Bool { flow?.busy == true || writing }

    private var connectionBlock: PartFace.Block {
        var fields: [PartFace.FormField] = []
        if words.way == .key {
            fields.append(.init(id: "key", label: words.field, kind: "secret",
                placeholder: holdsCredential && !modePending ? "Leave empty to keep the saved key" : words.placeholder))
        }
        var submit: [PartFace.Action] = []
        if words.way == .key || words.way == .savedSignIn {
            submit.append(.init(id: "save", label: "Save", role: .primary, call: .init("provider.save"), unavailable: entryIssue))
        }
        submit += [
            .init(id: "test", label: "Test connection", call: .init("provider.test"), unavailable: entryIssue),
            .init(id: "remove", label: words.removeLabel, role: .destructive, call: .init("provider.remove")),
            .init(id: "read", label: "Read account again", call: .init("provider.read"))
        ]
        return .init(kind: "form", key: key, fields: fields, submit: submit, protected: true,
            receiver: FaceSecretReceiver.saveProviderConnection.name, doors: ["mac"])
    }

    var body: some View {
        let height = room?.size?.height ?? NSScreen.main?.visibleFrame.height ?? ShellSheetSize.setup.ideal.height
        UpTo(height: height) {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.xl) {
                        heading
                        step
                        if provider.auth_status.eligible && !modePending { chatModel }
                        if hasOtherWays { otherWays }
                        if hasCare { care }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, NativeAgentSpacing.xl)
                    .padding(.top, NativeAgentSpacing.xl)
                    .padding(.bottom, NativeAgentSpacing.sm)
                }
                .scrollBounceBehavior(.basedOnSize)
                footer.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minWidth: ShellSheetSize.setup.minimum.width, idealWidth: ShellSheetSize.setup.ideal.width, alignment: .top)
        .animation(NativeAgentMotion.glide, value: phase)
        .onExitCommand { if !writing { close() } }
        .onChange(of: provider) { _, current in
            if flow != nil, !typed, !writing { baseline = current }
        }
        .task { if entryIssue != nil { await refreshBaseline() } }
        .confirmationDialog(words.removeLabel + "?", isPresented: $confirmingRemove, titleVisibility: .visible) {
            Button(words.removeLabel, role: .destructive) { form.run("remove") }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("I'll stop using this account until you connect it again.")
        }
        .confirmationDialog("Clear the pasted key?", isPresented: Binding(get: { askingMode != nil }, set: { if !$0 { askingMode = nil } }),
                            titleVisibility: .visible) {
            Button("Clear it and switch", role: .destructive) { chosenMode = askingMode; askingMode = nil }
            Button("Keep the key", role: .cancel) { askingMode = nil }
        } message: {
            Text("Switching the way to connect clears the key you pasted. Nothing is saved until you choose Save.")
        }
        .id(provider.provider_id)
    }

    private func switchMode(to next: String) {
        if form.holdsEntry { askingMode = next } else { chosenMode = next }
    }

    private func refreshBaseline() async {
        if let current = try? await readAccount().account { baseline = current; staleNote = nil }
    }

    private func signIn() {
        guard let flow else { return }
        usesToken = false
        lastConnect = nil
        flow.start(appModel)
    }

    private var phase: String {
        [connected ? "connected" : "open", flow?.running == true ? "running" : "", typed ? "typed" : "", mode ?? "", usesToken ? "token" : "",
         showsModel ? "model" : "", showsOtherWays ? "ways" : "", showsCare ? "care" : "", staleNote ?? "",
         session.operation(for: key)?.outcome?.words ?? "", tokenSession.operation(for: "anthropic.setup")?.outcome?.words ?? ""]
            .joined(separator: ".")
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            Text(provider.shownName)
                .font(ShellType.title)
                .foregroundStyle(ShellInk.text)
                .accessibilityAddTraits(.isHeader)
            if let status {
                Text(status.words)
                    .font(ShellType.labelMedium)
                    .foregroundStyle(status.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .transition(.opacity)
            }
        }
    }

    private var status: (words: String, ink: ShellInk)? {
        let state = provider.auth_status
        if let check = session.operation(for: key), check.submission.action == "test", let words = check.outcome?.words,
           !typed, state.detail.contains(words) { return nil }
        if ["ready", "saved"].contains(state.state), lastConnect == nil, flow?.provider == .anthropic { return (state.detail, .calm) }
        let done = lastConnect ?? savedWords.connected
        switch state.state {
        case "ready": return (done + " and working.", .calm)
        case "saved": return (done + ". Not tested yet.", .calm)
        case "failed", "rejected", "unavailable", "needs_install": return (state.detail, .trouble)
        case "needs_oauth" where hasSavedSetup: return (state.detail, .trouble)
        default: return nil
        }
    }

    @ViewBuilder private var step: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                Text(words.lead)
                    .font(ShellType.body)
                    .foregroundStyle(ShellInk.text)
                if let note = words.note {
                    Text(note)
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if case .setupToken(let command) = words.way {
                commandLine(command)
                AnthropicSetupTokenInput(words: words, session: tokenSession, handle: token, close: onDone) {
                    lastConnect = "Setup token saved"
                    await refreshBaseline()
                }
            }
            if let flow, flow.running {
                HStack(spacing: NativeAgentSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in to \(flow.provider.displayShort) in your browser. I'll pick it up here.")
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.quiet)
                }
                .transition(.opacity)
            }
            if let flow, let error = flow.lastError ?? OAuthSignInPresentation.status(of: flow.provider, in: appModel)?.error {
                Text(error)
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.trouble)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            FaceProtectedForm(face: PartFace(sections: [.init(id: key, rows: [], block: connectionBlock)]), receiver: .saveProviderConnection,
                session: session, validationFree: ["read", "remove"], close: onDone, handle: form, perform: perform)
            if words.way == .key {
                Text("I keep the key on this Mac. Your provider may charge for my work, including work I start on my own.")
                    .font(ShellType.caption)
                    .foregroundStyle(ShellInk.quiet)
            }
            if let issue = entryIssue ?? staleNote {
                HStack(spacing: NativeAgentSpacing.sm) {
                    Text(issue)
                        .font(ShellType.label)
                        .foregroundStyle(ShellInk.trouble)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Read account again") { form.run("read") }
                        .font(ShellType.labelMedium)
                        .buttonStyle(.shellPlain)
                        .disabled(busy)
                }
            }
        }
    }

    private func fold(_ title: String, open: Binding<Bool>) -> some View {
        Button { withAnimation(NativeAgentMotion.glide) { open.wrappedValue.toggle() } } label: {
            HStack(spacing: NativeAgentSpacing.xs) {
                Text(title)
                Image(systemName: "chevron.right")
                    .font(ShellType.glyph)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .font(ShellType.labelMedium)
        .buttonStyle(.shellPlain)
        .accessibilityValue(open.wrappedValue ? "Open" : "Folded")
    }

    private func commandLine(_ command: String) -> some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            Text(command)
                .font(ShellType.mono)
                .foregroundStyle(ShellInk.text)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button(copied ? "Copied" : "Copy") {
                copied = MacClipboard.copy(command)
                if !copied { appModel.systemToasts.push(error: MacClipboard.copyFailure) }
            }
            .font(ShellType.labelMedium)
            .buttonStyle(.shellPlain)
        }
        .padding(.leading, NativeAgentSpacing.md)
        .padding(.trailing, NativeAgentSpacing.xs)
        .padding(.vertical, NativeAgentSpacing.xs)
        .quietCard(in: RoundedRectangle(cornerRadius: ShellRadius.card, style: .continuous))
    }

    private var chatModel: some View {
        let routing = appModel.face.slot(.settings).select("providers.chatRouting", as: SettingsFace.self) { $0?.providers.snapshot?.routing }
        let current = currentModel(for: provider, in: routing)
        let needsModel = routing?.preferences["chat"]?.model.isEmpty != false
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.eyebrowGap) {
            if !needsModel { fold(current == nil ? "Use for Chat (optional)" : "Chat model", open: $showsModel) }
            if needsModel || showsModel {
                FaceView(face: .init(sections: [.init(id: "provider.chat_model", rows: [modelRow(current)])]),
                    door: ClosureFaceDoor(open: { _ in }, waitingOn: "the Chat model", perform: chooseModel), session: session)
            }
        }
    }

    private var otherWayButtons: [(title: String, action: () -> Void)] {
        words.otherWays.compactMap { way -> (title: String, action: () -> Void)? in
            switch way {
            case .signIn(let account) where flow?.provider == account && !signedIn:
                return ("Sign in with \(account.displayShort) in the browser", signIn)
            case .setupToken where !connected: return ("Paste a setup token instead", { usesToken = true })
            case .key: return ("Use an API key instead", { switchMode(to: "api_key") })
            case .savedSignIn: return ("Use the sign-in saved in its provider file instead", { switchMode(to: "oauth") })
            default: return nil
            }
        }
    }
    private var hasOtherWays: Bool { offersCodexSession || !otherWayButtons.isEmpty || (chosenMode != nil && modePending) }

    private var otherWays: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.eyebrowGap) {
            fold("Other ways to connect", open: $showsOtherWays)
            if showsOtherWays {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                    if offersCodexSession, let flow { CodexCLIOfferView(flow: flow) }
                    ForEach(Array(otherWayButtons.enumerated()), id: \.offset) { _, way in
                        Button(way.title, action: way.action)
                            .font(ShellType.labelMedium)
                            .buttonStyle(.shellPlain)
                            .shellControlSurface()
                            .disabled(busy)
                    }
                    if chosenMode != nil, modePending {
                        Button("Keep the saved way") { chosenMode = nil }
                            .font(ShellType.labelMedium)
                            .buttonStyle(.shellPlain)
                            .disabled(busy)
                    }
                }
                .padding(.leading, ShellPlainButtonStyle.wordPad)
            }
        }
    }

    private var offersCodexSession: Bool {
        provider.provider_id == OAuthProvider.chatgpt.id && !signedIn && CodexCLIOfferView.offer(in: appModel) != nil
    }

    private var careButtons: [(title: String, destructive: Bool, disabled: Bool, action: () -> Void)] {
        var buttons: [(title: String, destructive: Bool, disabled: Bool, action: () -> Void)] = []
        if let flow, signedIn {
            if case .signIn = words.way { buttons.append(("Sign in again", false, busy, signIn)) }
            buttons.append(("Sign out of \(flow.provider.displayShort)", false, writing || flow.acting, { flow.act(.signOutProvider(id: flow.provider.id), appModel) }))
        }
        if hasSavedSetup { buttons.append((words.removeLabel, true, busy, { confirmingRemove = true })) }
        return buttons
    }
    private var hasCare: Bool { !careButtons.isEmpty }

    private var care: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.eyebrowGap) {
            fold("Manage this account", open: $showsCare)
            if showsCare {
                HStack(spacing: NativeAgentSpacing.sm) {
                    ForEach(Array(careButtons.enumerated()), id: \.offset) { _, button in
                        Button(button.title, role: button.destructive ? .destructive : nil, action: button.action)
                            .disabled(button.disabled)
                    }
                    Spacer(minLength: 0)
                }
                .font(ShellType.labelMedium)
                .buttonStyle(.shellPlain)
                .padding(.leading, ShellPlainButtonStyle.wordPad)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            if showsTest {
                let check = session.operation(for: key)
                let testing = check?.submission.action == "test" && check?.outcome == nil
                Button { form.run("test") } label: { footerLabel(testing ? "Checking…" : "Test connection") }
                    .buttonStyle(.shellPlain)
                    .disabled(busy || entryIssue != nil)
                    .help(entryIssue ?? "Check the connection with the provider. Not needed before Done.")
            }
            Spacer(minLength: 0)
            if let secondary {
                Button(role: .cancel, action: secondary.action) { footerLabel(secondary.title) }
                    .buttonStyle(.shellPlain)
                    .keyboardShortcut(.cancelAction)
                    .disabled(secondary.disabled)
            }
            Button(action: primary.action) { footerLabel(primary.title) }
                .buttonStyle(ProviderPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(primary.disabled)
                .help(primary.help ?? primary.title)
        }
        .font(ShellType.labelMedium)
        .padding(.horizontal, NativeAgentSpacing.xl)
        .padding(.vertical, NativeAgentSpacing.lg)
    }

    private func footerLabel(_ title: String) -> some View {
        Text(title).frame(minWidth: NativeAgentSpacing.xl * 3, minHeight: NativeAgentShellLayout.glyphButtonSize)
    }

    private var showsTest: Bool {
        !modePending && (holdsCredential || (words.way == .key && form.holdsEntry))
    }

    private var secondary: (title: String, action: () -> Void, disabled: Bool)? {
        if let flow, flow.running { return ("Cancel sign-in", { flow.cancel() }, false) }
        if connected && !typed { return nil }
        return ("Cancel", close, writing)
    }

    private var primary: (title: String, action: () -> Void, disabled: Bool, help: String?) {
        let done = (title: "Done", action: close, disabled: writing, help: String?.none)
        if let flow, flow.running { return ("Signing in…", {}, true, nil) }
        if connected && !typed { return done }
        switch words.way {
        case .signIn(let account):
            return ("Sign in with " + account.displayShort, signIn, busy, nil)
        case .key:
            if form.holdsEntry { return ("Save", { form.run("save") }, busy || entryIssue != nil, entryIssue) }
            return ("Save", {}, true, "Paste the key first.")
        case .setupToken:
            if token.holdsEntry { return ("Save", { token.run("save") }, busy, nil) }
            return ("Save", {}, true, "Paste the setup token first.")
        case .savedSignIn:
            return ("Save", { form.run("save") }, busy || entryIssue != nil, entryIssue)
        }
    }

    private func close() {
        guard !writing else { return }
        if token.holdsEntry, token.attached { token.requestClose() }
        else if form.attached { form.requestClose() }
        else { onDone() }
    }

    private func modelRow(_ current: String?) -> PartFace.Row {
        let split = ChatComposerModelGroup.splitsByVendor(provider.models.map(\.id))
        let options = provider.models.compactMap { row -> PartFace.Control.Option? in
            guard row.id == current || (ModelSlot.mayHold(row.id, row: row, savedInSlot: current)
                && chatChoice(for: row, providerID: provider.provider_id) != nil) else { return nil }
            let label = row.offer_note.map { "\(row.name) (\($0))" } ?? row.menuName
            let path = ChatComposerModelGroup.menuPath(account: provider.shownName, modelID: row.id, name: label, splitByVendor: split)
            return .init(id: row.id, label: label, path: split ? Array(path.dropFirst()) : nil)
        }
        if options.isEmpty {
            let issue = provider.offeredModels.isEmpty ? ModelSlot.refusal(note: provider.models_note, accountName: provider.shownName)
                : "I couldn't read the thinking choices. Refresh the models in Providers."
            return .init(id: "provider.chat_model", title: "Model for Chat", detail: issue)
        }
        return .init(id: "provider.chat_model", title: "Model for Chat", detail: provider.models.first { $0.id == current }?.listedRates,
            control: .choice(options, selected: current, call: .init("provider.chat_model")))
    }
    private func currentModel(for account: ProviderInfo, in routing: ProviderRoutingSnapshot?) -> String? {
        guard let routing, routing.activeProviders["chat"] == account.provider_id else { return nil }
        if let model = routing.preferences["chat"]?.model, !model.isEmpty { return model }
        return routing.pinnedModels["chat"]
    }
    private func chatChoice(for row: ProviderModelInfo, providerID: String) -> ProviderTurnChoice? {
        guard let efforts = row.supported_reasoning_efforts, let effort = row.default_reasoning_effort, !effort.isEmpty,
              efforts.isEmpty || efforts.contains(effort) else { return nil }
        return .init(provider: providerID, model: row.id, reasoningEffort: effort, fast: false)
    }
    private func revision() throws -> String {
        guard let revision = baseline.connectionRevision else {
            throw WireFailure(code: "provider_baseline_unavailable", message: "Read the account again before saving or testing it.",
                cause: nil, effects: .none)
        }
        return revision
    }
    private func readAccount() async throws -> (account: ProviderInfo, snapshot: ProviderSettingsSnapshot, chatChoice: ProviderTurnChoice?) {
        let reply = try await appModel.protectedFormAct(.readProviderAccount(id: provider.provider_id))
        guard case .provider(let saved) = reply, let snapshot = saved.snapshot,
              let current = snapshot.providers.first(where: { $0.provider_id == provider.provider_id }) else {
            throw WireFailure(code: "provider_unavailable", message: "This account has not been read.", cause: nil, effects: .none)
        }
        return (current, snapshot, saved.chatChoice)
    }

    private func chooseModel(_ input: FaceActSubmission) async -> FaceActOutcome {
        guard let model = input.value, !model.isEmpty else {
            return .interrupted(WireFailure(code: "model_required", message: "Choose a model for Chat.", cause: nil, effects: .none))
        }
        let id = provider.provider_id
        var writeBaseline: ProviderRoutingSnapshot?
        do {
            let read = try await readAccount()
            let row = read.account.models.first { $0.id == model }
            let requested = row.flatMap { chatChoice(for: $0, providerID: id) }
            var routing = read.snapshot.routing
            if !input.checking {
                let current = currentModel(for: read.account, in: routing)
                guard ModelSlot.mayHold(model, row: row, savedInSlot: current) else {
                    throw WireFailure(code: "provider_model_unavailable",
                        message: ModelSlot.refusal(note: read.account.models_note, accountName: read.account.display_name),
                        cause: nil, effects: .none)
                }
                guard read.account.auth_status.eligible else {
                    throw WireFailure(code: "provider_not_connected", message: "Connect this account before choosing a model for Chat.",
                        cause: nil, effects: .none)
                }
                guard let requested else {
                    throw WireFailure(code: "provider_thinking_unavailable", message: "This model has no usable thinking default. Refresh its models in Providers.",
                        cause: nil, effects: .none)
                }
                try Task.checkCancellation()
                writeBaseline = routing
                let reply = try await appModel.checkedFaceAct(.saveChatChoice(.init(choice: requested, expectedBaseline: read.chatChoice,
                    expectedRevision: routing.revision)))
                guard case .provider(let readback) = reply, let snapshot = readback.snapshot else { throw unconfirmed() }
                routing = snapshot.routing
            }
            guard let requested, let saved = routing.preferences["chat"],
                  routing.activeProviders["chat"] == id, routing.pinnedModels["chat"] == model,
                  saved.reasoningEffort == requested.reasoningEffort, saved.serviceTier == "default" else {
                return .init(words: "Could not confirm this model and its settings as the saved Chat default.", effects: .unknown)
            }
            return .init(words: "Chat now uses this model.", effects: .known, accepted: true, committed: [.init(id: "value", value: .string(model))])
        } catch {
            let outcome = FaceActOutcome.interrupted(error)
            guard var failure = outcome.failure else { return outcome }
            if failure.code == "body_act_failed" { failure.message = failure.cause ?? failure.message }
            if let writeBaseline {
                if failure.code == "body_act_failed", let current = try? await readAccount(),
                   current.snapshot.routing == writeBaseline {
                    failure.effects = .none
                }
            } else if !input.checking {
                if error is CancellationError { failure.message = "Cancelled before saving the Chat model." }
                else if failure.code == "page_reply_unconfirmed" { failure.message = "Could not read the account before saving the Chat model." }
                failure.effects = .none
            }
            return .interrupted(failure)
        }
    }
    private func perform(_ input: FaceProtectedSubmission) async -> FaceActOutcome {
        let submission = input.submission
        do {
            if submission.action == "read" || (submission.checking && submission.action == "test") {
                let current = try await readAccount().account
                baseline = current
                staleNote = nil
                if submission.checking && submission.action == "test" {
                    return .init(words: "I couldn't confirm that test's result. Test connection again to check.", effects: .none, accepted: true)
                }
                return .init(words: "Account read again.", effects: .none, accepted: true)
            }
            if submission.action == "remove" {
                var outcome: FaceActOutcome
                if submission.checking {
                    outcome = try .reply(await appModel.protectedFormAct(.readCredential(.providerRemoval(provider.provider_id))))
                } else {
                    let reply = try await appModel.protectedFormAct(.disconnectProvider(id: provider.provider_id))
                    guard case .committed(let saved) = reply else { throw unconfirmed() }
                    outcome = .init(words: "Sign-in removed.", failure: saved.publicationFailure, effects: saved.effects,
                        accepted: true, committed: [.init(id: "key")])
                }
                guard outcome.accepted, !outcome.unresolved else { return outcome }
                baseline.connectionRevision = nil
                if outcome.failure == nil {
                    do { baseline = try await readAccount().account }
                    catch {
                        outcome.failure = WireFailure(code: "provider_readback_failed",
                            message: "Sign-in was removed, but the updated account could not be read. Read the account again before saving or testing.",
                            cause: error.localizedDescription, effects: .known)
                    }
                }
                return outcome
            }
            guard let mode else {
                throw WireFailure(code: "provider_mode_required", message: "This account offers no way to connect. Read it again.", cause: nil, effects: .none)
            }
            let secret = mode == "api_key" ? input.secrets["key"] : nil
            if submission.checking {
                let request = ProviderConnectionWrite(id: provider.provider_id, secret: secret, authMode: mode, defaultModel: "", expectedRevision: nil)
                return try FaceActOutcome.reply(await appModel.protectedFormAct(.readCredential(.provider(request))))
            }
            if submission.action == "test" {
                let request = ProviderTestRequest(id: provider.provider_id, authMode: mode, secret: secret, displayedRevision: try revision())
                do {
                    return .init(words: try await testConnection(request), effects: .none, accepted: true)
                } catch let failure as WireFailure where failure.code == "provider_conflict" {
                    staleNote = "Read this account again to continue."
                    throw failure
                }
            }
            let sent = try revision()
            let reply: FaceActReply
            do {
                reply = try await appModel.protectedFormAct(.saveProviderConnection(.init(id: provider.provider_id,
                    secret: secret, authMode: mode, defaultModel: "", expectedRevision: sent)))
            } catch {
                if (error as? WireFailure)?.effects == FaceEffects.none,
                   let current = try? await readAccount().account, current.connectionRevision != sent {
                    baseline = current
                    staleNote = "This account changed while you were here. I read it again; save once more."
                }
                throw error
            }
            guard case .provider(let committed) = reply,
                  let saved = committed.snapshot?.providers.first(where: { $0.provider_id == provider.provider_id }) else { throw unconfirmed() }
            baseline = saved
            if saved.auth_status.eligible, committed.snapshot?.chatCanBegin == false { showsModel = true }
            chosenMode = nil
            var fields: [FaceCommittedField] = [.init(id: "authMode", value: saved.auth_mode.map(PartFace.Value.string))]
            if mode == "api_key" { fields.append(.init(id: "key")) }
            return .init(effects: .known, accepted: true, committed: fields)
        } catch { return .interrupted(error) }
    }
    private func testConnection(_ request: ProviderTestRequest) async throws -> String? {
        let reply = try await appModel.protectedFormAct(.testProvider(request))
        guard case .providerTest(let probe) = reply else {
            throw PartCallError(code: "provider_test_unconfirmed", message: "The provider did not return a connection test result.")
        }
        let result = probe.result
        switch result.verdict {
        case .passed:
            if request.secret?.isEmpty == false { return "That key passed the check. Choose Save to keep it." }
            guard probe.credentialReady && probe.credentialMatches else { return "The account changed. Read it again before checking." }
            return result.error
        case .failed: return result.error ?? "I couldn’t check the connection."
        case .missingCredential: return "Paste a key first, then test it."
        case .unsupported: return "This way of connecting has no test. It stays unchecked."
        case .unrecognized: return "I couldn't read the result of that check."
        }
    }
    private func unconfirmed() -> WireFailure {
        .init(code: "provider_reply_unconfirmed", message: "Not sure that saved. Check the account again.", cause: nil, effects: .unknown)
    }
}
