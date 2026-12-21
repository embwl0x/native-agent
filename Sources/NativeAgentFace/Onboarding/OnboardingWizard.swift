import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `OnboardingWizard.swift` | Shared onboarding pages with native identity commands, recovery and OAuth leaves |



struct OnboardingWizard: View {
    let onComplete: () -> Void

    @Environment(AppModel.self) private var appModel: AppModel?
    @State private(set) var state = OnboardingWizardState()
    @State private var scroll = ScrollPosition(edge: .top)
    init(onComplete: @escaping () -> Void) {
        self.onComplete = onComplete
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.lg) {
                header
                step
                    .motionArrival()
                    .id(state.step)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, NativeAgentSpacing.xl)
            .padding(.top, NativeAgentSpacing.pageTop)
            .padding(.bottom, NativeAgentSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($scroll)
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: state.step) { _, _ in scroll.scrollTo(edge: .top) }
        .shellSheetFrame(.setup)
        .houseSheet()
        .macFaceStyle()
        .task {
            state.draftOwner = appModel
            let startup = Task { await loadOnboardingState() }
            state.startupTask = startup
            defer { state.startupTask = nil }
            await withTaskCancellationHandler { await startup.value } onCancel: { startup.cancel() }
        }
    }

    private var header: some View {
        HStack(spacing: NativeAgentSpacing.md) {
            Group {
                if appModel != nil { AgentMarkAlive(state: markState) }
            }
            .frame(width: NativeAgentShellLayout.avatarSize, height: NativeAgentShellLayout.avatarSize)
            Spacer(minLength: NativeAgentSpacing.md)
            if state.step.rawValue < OnboardingWizardState.Step.building.rawValue {
                Text(ShellWords.step(state.step.rawValue + 1, of: OnboardingWizardState.interactiveStepCount))
                    .font(ShellType.label)
                    .foregroundStyle(ShellInk.quiet)
            }
        }
    }

    private var markState: AgentActivity.Kind {
        switch state.step {
        case .building: .acting
        case .error: .trouble
        case .identity, .provider, .done, .profileRepair: .rest
        }
    }

    @ViewBuilder private var step: some View {
        switch state.step {
        case .identity:   IdentityAndAbilitiesStep(state: state) { await handleContinue() }
        case .provider:   ProviderConnectStep(state: state) { await handleContinue() }
        case .building:   BuildingStep(state: state)
        case .done:       DoneStep(state: state, onComplete: onComplete)
        case .profileRepair:
            ProfileRepairStep(
                state: state,
                onSave: { await submitProfileRepair($0) },
                onRecheck: { await loadOnboardingState() }
            )
        case .error:      ErrorStep(state: state, onRetry: {
            await loadOnboardingState()
        }, onReset: state.pendingRecoveryNeedsReset ? {
            await resetPendingOnboarding()
        } : nil)
        }
    }


    func setupModel() -> AppModel? {
        guard let appModel else {
            state.errorMessage = "Setup is unavailable because the app model is missing."
            state.step = .error
            return nil
        }
        return appModel
    }

    private func handleContinue() async {
        guard state.canContinue else { return }
        switch state.step {
        case .identity:
            state.agentName = state.trimmedAgentName
            state.userName = state.trimmedUserName
            state.step = .provider
        case .provider:
            await submitOnboarding()
        case .building, .done, .error, .profileRepair:
            break
        }
    }

    private func submitOnboarding() async {
        guard let appModel = setupModel() else { return }
        state.step = .building
        do {
            try await appModel.completeOnboarding(
                agentName: state.trimmedAgentName,
                personaType: state.personaType,
                userName: state.trimmedUserName
            )
            await finishSuccessfulOnboarding()
        } catch {
            state.errorMessage = FaceActionFeedback.message(error, action: "finish setup")
            state.step = .error
        }
    }

    func finishSuccessfulOnboarding() async {
        state.releaseNames(agent: state.agentName, user: state.userName)
        if state.profileRepairOnly { state.step = .done } else { onComplete() }
    }

}


private struct IdentityAndAbilitiesStep: View {
    @Bindable var state: OnboardingWizardState
    let onContinue: () async -> Void
    private var face: PartFace {
        var sections: [PartFace.Section] = [
            .init(id: "onboarding.names", rows: [], block: .init(kind: "form", key: "onboarding.names", fields: [
                .init(id: "user", label: "Your name", value: .string(state.userName), required: true),
                .init(id: "agent", label: "Agent name", value: .string(state.agentName), required: true)
            ], submit: [.init(id: "continue", label: "Continue", role: .primary, call: .init("onboarding.names.continue"))]))
        ]
        sections.append(.init(id: "onboarding.abilities", title: "What I can help with", rows: state.abilities, folded: true))
        return PartFace(title: "Let's start with names.", line: "The name I came with is only a suggestion. Call me anything you like; either name can change later.",
                        sections: sections)
    }
    var body: some View {
        FaceView(face: face, door: ClosureFaceDoor(open: { _ in }, waitingOn: "setup") { input in
            guard case .string(let agent)? = input.values?["agent"], case .string(let user)? = input.values?["user"] else {
                return .interrupted(WireFailure(code: "names_required", message: "Enter both names.", cause: nil, effects: .none))
            }
            if let issue = NativeAgentIdentity.userNameValidationMessage(user) {
                return .interrupted(WireFailure(code: "name_invalid", message: issue, cause: nil, effects: .none, fields: ["user": issue]))
            }
            if let issue = NativeAgentIdentity.nameValidationMessage(agent.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return .interrupted(WireFailure(code: "name_invalid", message: issue, cause: nil, effects: .none, fields: ["agent": issue]))
            }
            state.agentName = agent; state.userName = user
            await onContinue()
            return .init(effects: .none, accepted: true)
        }, session: state.forms)
    }
}

private struct ProviderConnectStep: View {
    @Bindable var state: OnboardingWizardState
    let onContinue: () async -> Void
    @Environment(AppModel.self) private var appModel
    @State private var configureSheet: String?
    private var modelRow: PartFace.Row? {
        appModel.face.slot(.page("providers")).select("providers.chat_model", as: PartFaceSnapshot.self) {
            $0?.drawnFace?.allRows.first { $0.id == "providers.chat_model" }
        }
    }
    private var accounts: [PartFace.Row] {
        state.providers.filter { $0.auth_modes.contains("api_key") }.map { provider in
            .init(id: provider.provider_id, title: provider.display_name, detail: provider.auth_status.detail,
                actions: [.init(id: "configure", label: "Add key", call: .init("onboarding.provider.open", ["id": .string(provider.provider_id)]))])
        }
    }
    private func face(modelRow: PartFace.Row?) -> PartFace {
        var sections: [PartFace.Section] = [
            .init(id: "onboarding.accounts", title: "Or use an API key", rows: accounts, folded: true)
        ]
        if state.providerConnected {
            let options = state.modelOptions
            let waiting = state.providers.filter { $0.auth_status.eligible && $0.offeredModels.isEmpty }.compactMap(\.models_note)
            if options.isEmpty {
                sections.append(.init(id: "onboarding.model.waiting", rows: [
                    .init(id: "onboarding.model.waiting", title: "No models to choose yet",
                          detail: (waiting + ["Read accounts again to ask."]).joined(separator: " "), tone: .attention)
                ]))
            }
            if !options.isEmpty || state.savingModel {
                let folded = state.chatCanBegin && !state.savingModel
                sections.append(.init(id: "onboarding.model", title: folded ? "Change Chat model" : nil, rows: [], folded: folded, block: .init(
                    kind: "form", key: "onboarding.model", fields: [
                        .init(id: "model", label: "Chat model", kind: "choice",
                            value: .string(appModel.displayedChatProvider + "::" + appModel.displayedChatModel), required: true, options: options)
                    ], submit: [.init(id: "model", label: "Use this model", role: state.modelRequired ? .primary : nil, call: modelRow?.control?.call)])))
            }
        }
        sections.append(.init(id: "onboarding.navigation", rows: [
            .init(id: "onboarding.navigation", title: state.retainedModel.map { "Ready to finish: Chat keeps \($0), saved before; the account does not list it now" }
                    ?? (state.chatCanBegin ? "Ready to finish"
                    : state.modelRequired ? "Choose a Chat model to finish"
                    : state.providerConnected ? "Chat begins once a model is chosen, here or later in Providers"
                    : "You can connect later in Providers"),
                detail: state.providerLoadError, actions: [
                    .init(id: "back", label: "Back", call: .init("onboarding.back")),
                    .init(id: "read", label: "Read accounts again", call: .init("onboarding.providers.read")),
                    .init(id: "continue", label: state.chatCanBegin || state.modelRequired ? "Continue" : "Skip for now",
                        role: state.modelRequired ? nil : .primary, call: .init("onboarding.finish"), unavailable: state.providerWait)
                ])]))
        return PartFace(title: "Connect an AI account.", line: "Use your subscription or an API key. I need a connected account to chat.", sections: sections)
    }
    var body: some View {
        let modelRow = self.modelRow
        let face = self.face(modelRow: modelRow)
        let shownProvider = configureSheet
        VStack(alignment: .leading, spacing: NativeAgentSpacing.section) {
            FaceView(face: PartFace(title: face.title, line: face.line, sections: []), door: ReadOnlyFaceDoor(), session: state.forms)
            VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                OAuthSignInButton.accountButtons()
                Button { configureSheet = OAuthProvider.anthropic.id } label: {
                    Text("Use a Claude subscription").frame(minHeight: NativeAgentShellLayout.glyphButtonSize)
                }
                .font(ShellType.labelMedium)
                .buttonStyle(.shellPlain)
                .shellControlSurface()
            }
            FaceView(face: PartFace(sections: face.sections).stampingPageRevision(modelRow?.pageRevision),
                     door: door, session: state.forms)
        }
        .sheet(isPresented: Binding(get: { configureSheet != nil }, set: { if !$0 { configureSheet = nil } })) {
            if let provider = shownProvider {
                ProviderConfigSheet(providerID: provider) { configureSheet = nil }.environment(appModel)
            }
        }
        .task { await state.reloadProviders(refresh: { await appModel.loadProvidersForChat() }) }
        .modifier(FaceObservation(demand: .key(.page("providers"))))
    }
    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, waitingOn: "your account") { input in
            do {
                switch input.action {
                case "configure":
                    guard case .string(let id)? = input.expectedCall.args["id"] else {
                        throw WireFailure(code: "account_missing", message: "Read the accounts again.", cause: nil, effects: .none)
                    }
                    configureSheet = id
                case "model":
                    guard case .string(let model)? = input.values?["model"] else {
                        throw WireFailure(code: "model_required", message: "Choose a model.", cause: nil, effects: .none)
                    }
                    let reply = try await appModel.protectedFormAct(.pageAct(.init(page: "providers", row: "providers.chat_model", action: "set",
                        value: .string(model), expectedRevision: nil, expectedCall: input.expectedCall.setting(.string(model)),
                        answers: true, operation: input.id, checking: input.checking,
                        expectedPageRevision: input.expectedPageRevision)))
                    let outcome = try FaceActOutcome.reply(reply)
                    if let failure = outcome.failure { throw failure }
                    guard outcome.accepted, !outcome.unresolved else { return outcome }
                    return .init(words: "Chat model saved.", effects: .known, accepted: true, committed: [.init(id: "model", value: .string(model))])
                case "back": state.goBack()
                case "read": await state.reloadProviders(refresh: { await appModel.loadProvidersForChat() })
                case "continue":
                    if let wait = state.providerWait {
                        throw WireFailure(code: "setup_not_ready", message: wait, cause: nil, effects: .none)
                    }
                    await onContinue()
                default:
                    throw WireFailure(code: "setup_action_unknown", message: "Read this setup page again.", cause: nil, effects: .none)
                }
                return .init(effects: .none, accepted: true)
            } catch { return .interrupted(error) }
        }
    }
}

private struct BuildingStep: View {
    let state: OnboardingWizardState
    var body: some View {
        FaceView(face: PartFace(title: "Getting ready…", line: "Saving your setup on this Mac.", sections: [
            .init(id: "onboarding.building", style: .waiting, rows: [.init(id: "building", title: "Waiting on setup", tone: .live,
                actions: [.init(id: "cancel", label: "Cancel setup", call: .init("onboarding.cancel"))])])
        ]), door: ClosureFaceDoor(open: { _ in }) { _ in
            state.startupTask?.cancel()
            for operation in state.forms.operations.values where operation.item.row != "building" {
                state.forms.cancel(operation.item)
            }
            return .init(words: "Canceling setup…", effects: .none, accepted: true)
        }, session: state.forms)
    }
}
