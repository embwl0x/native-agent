import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `OnboardingSetupPage.swift` | The one setup page: an account in one press, our names filled in, and Start; other accounts, the Chat model and an agent brought from another Mac stand beside them |

struct OnboardingSetupPage: View {
    @Bindable var state: OnboardingWizardState
    let onStart: () async -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var configureSheet: String?

    private var arriving: Bool { state.copies.contains { $0.id == OnboardingFace.arrivingItem } }

    private var modelRow: PartFace.Row? {
        appModel.face.slot(.page("providers")).select("providers.chat_model", as: PartFaceSnapshot.self) {
            $0?.drawnFace?.allRows.first { $0.id == "providers.chat_model" }
        }
    }

    private var top: PartFace {
        if arriving {
            return PartFace(title: "Bringing your agent here.",
                            sections: [.init(id: "onboarding.copies", rows: state.copies)])
        }
        let title = state.providerConnected ? "Your account is connected." : "Sign in with one account."
        let line = state.providerConnected ? "Check our names below. You can change them later." : "I use it to answer you. You can also sign in later in Chat."
        return PartFace(title: title, line: line,
            sections: state.copies.isEmpty ? [] : [.init(id: "onboarding.copies", title: "Bring an agent you already have", rows: state.copies)])
    }

    private var names: PartFace.Section {
        .init(id: "onboarding.names",
            footer: "With iCloud Drive on, I back up our chats, my memories and files monthly once we have a chat or a memory.",
            rows: [], block: .init(kind: "form", key: "onboarding.names", fields: [
                .init(id: "user", label: "Your name", value: .string(state.userName), required: true),
                .init(id: "agent", label: "Agent name", value: .string(state.agentName), required: true)
            ], submit: [.init(id: "start", label: state.startLabel, role: state.chatCanBegin ? .primary : nil,
                call: .init("onboarding.start"), unavailable: state.providerWait)]))
    }

    private var standing: PartFace.Section? {
        let row: PartFace.Row? = if let issue = state.providerLoadError {
            PartFace.Row(id: "onboarding.accounts.read", title: "I couldn't read your accounts", detail: issue, tone: .attention, actions: [read])
        } else if let model = state.retainedModel {
            PartFace.Row(id: "onboarding.accounts.read", title: "Chat keeps \(model), saved before", detail: "The account does not list it now.", actions: [read])
        } else if state.providerConnected, state.modelOptions.isEmpty {
            PartFace.Row(id: "onboarding.accounts.read", title: "No models to choose yet",
                  detail: state.providers.filter { $0.auth_status.eligible && $0.offeredModels.isEmpty }.compactMap(\.models_note).joined(separator: " "),
                  tone: .attention, actions: [read])
        } else { nil }
        return row.map { .init(id: "onboarding.accounts.read", rows: [$0]) }
    }

    private var read: PartFace.Action { .init(id: "read", label: "Read accounts again", call: .init("onboarding.providers.read")) }

    private func rest(modelRow: PartFace.Row?) -> PartFace {
        var sections: [PartFace.Section] = [standing].compactMap { $0 }
        if state.providerConnected, !state.modelOptions.isEmpty || state.savingModel {
            let folded = state.chatCanBegin && !state.savingModel
            sections.append(.init(id: "onboarding.model", title: folded ? "Change Chat model" : nil, rows: [], folded: folded, block: .init(
                kind: "form", key: "onboarding.model", fields: [
                    .init(id: "model", label: "Chat model", kind: "choice",
                        value: .string(appModel.displayedChatProvider + "::" + appModel.displayedChatModel), required: true, options: state.modelOptions)
                ], submit: [.init(id: "model", label: "Use this model", role: state.modelRequired ? .primary : nil, call: modelRow?.control?.call)])))
        }
        if let own = appModel.face.slot(.page("settings")).select("settings.own_work", as: PartFaceSnapshot.self, {
            $0?.drawnFace?.allRows.first { $0.id == "settings.own_work" }
        }) {
            sections.append(.init(id: "onboarding.own", rows: [own]))
        }
        sections.append(names)
        let browser = Set(OAuthProvider.browser.map(\.id))
        let token: [PartFace.Row] = state.providers.filter { $0.provider_id == OAuthProvider.anthropic.id && !$0.auth_status.eligible }.map { provider in
            .init(id: provider.provider_id, title: provider.display_name, detail: "Use a setup token from Terminal instead of the browser.",
                actions: [.init(id: "configure", label: "Set up", call: .init("onboarding.provider.open", ["id": .string(provider.provider_id)]))])
        }
        let others: [PartFace.Row] = state.providers.filter { !browser.contains($0.provider_id) && $0.auth_modes.contains("api_key") }.map { provider in
            .init(id: provider.provider_id, title: provider.display_name, detail: provider.auth_status.detail,
                actions: [.init(id: "configure", label: "Add key", call: .init("onboarding.provider.open", ["id": .string(provider.provider_id)]))])
        }
        sections.append(.init(id: "onboarding.accounts", title: "Other ways to connect", rows: token + others, folded: true))
        sections.append(.init(id: "onboarding.abilities", title: "What I can help with", rows: state.abilities, folded: true))
        return PartFace(sections: sections)
    }

    var body: some View {
        let shownProvider = configureSheet
        VStack(alignment: .leading, spacing: NativeAgentSpacing.section) {
            FaceView(face: top, door: door, session: state.forms)
            if !arriving {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.md) { AccountSignInList() }
                FaceView(face: rest(modelRow: modelRow), door: door, session: state.forms)
            }
        }
        .environment(\.facePage, true)
        .sheet(isPresented: Binding(get: { configureSheet != nil }, set: { if !$0 { configureSheet = nil } })) {
            if let provider = shownProvider {
                ProviderConfigSheet(providerID: provider) { configureSheet = nil }.environment(appModel)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !arriving else { return }
            Task {
                do { _ = try await appModel.readOnboarding() }
                catch is CancellationError {}
                catch { SystemToastCenter.shared.push(error: FaceActionFeedback.message(error, action: "check for copies")) }
            }
        }
        .task { await state.reloadProviders() }
        .modifier(FaceObservation(demand: .key(.page("providers"))))
        .modifier(FaceObservation(demand: .key(.page("settings"))))
    }

    private var door: ClosureFaceDoor {
        ClosureFaceDoor(open: { _ in }, waitingOn: "setup") { input in
            do {
                switch input.action {
                case "set" where input.row == "settings.own_work":
                    let reply = try await appModel.protectedFormAct(.pageAct(.init(page: "settings", row: input.row, action: input.action,
                        value: input.value.map(PartFace.Value.string), expectedRevision: nil, expectedCall: input.expectedCall,
                        answers: true, operation: input.id, checking: input.checking)))
                    return try FaceActOutcome.reply(reply)
                case "bring":
                    guard case .string(let copy)? = input.expectedCall.args["id"], !copy.isEmpty else {
                        throw WireFailure(code: "copy_missing", message: "I can’t tell which copy to bring here.", cause: nil, effects: .none)
                    }
                    try await appModel.bringAgent(copy: copy)
                    return .init(effects: .known, accepted: true)
                case "leave":
                    try await appModel.leaveCopy()
                    return .init(effects: .known, accepted: true)
                case "configure":
                    guard case .string(let id)? = input.expectedCall.args["id"] else {
                        throw WireFailure(code: "account_missing", message: "Read the accounts again.", cause: nil, effects: .none)
                    }
                    configureSheet = id
                case "read": await state.reloadProviders()
                case "model": return try await chooseModel(input)
                case "start": try await start(input)
                default:
                    throw WireFailure(code: "setup_action_unknown", message: "Read this setup page again.", cause: nil, effects: .none)
                }
                return .init(effects: .none, accepted: true)
            } catch { return .interrupted(error) }
        }
    }

    private func start(_ input: FaceActSubmission) async throws {
        if let wait = state.providerWait { throw WireFailure(code: "setup_not_ready", message: wait, cause: nil, effects: .none) }
        guard case .string(let agent)? = input.values?["agent"], case .string(let user)? = input.values?["user"] else {
            throw WireFailure(code: "names_required", message: "Enter both names.", cause: nil, effects: .none)
        }
        let names = (agent: agent.trimmingCharacters(in: .whitespacesAndNewlines), user: user.trimmingCharacters(in: .whitespacesAndNewlines))
        if let issue = NativeAgentIdentity.userNameValidationMessage(names.user) {
            throw WireFailure(code: "name_invalid", message: issue, cause: nil, effects: .none, fields: ["user": issue])
        }
        if let issue = NativeAgentIdentity.nameValidationMessage(names.agent) {
            throw WireFailure(code: "name_invalid", message: issue, cause: nil, effects: .none, fields: ["agent": issue])
        }
        state.agentName = names.agent; state.userName = names.user
        await onStart()
    }

    private func chooseModel(_ input: FaceActSubmission) async throws -> FaceActOutcome {
        guard case .string(let model)? = input.values?["model"] else {
            throw WireFailure(code: "model_required", message: "Choose a model.", cause: nil, effects: .none)
        }
        let reply = try await appModel.protectedFormAct(.pageAct(.init(page: "providers", row: "providers.chat_model", action: "set",
            value: .string(model), expectedRevision: nil, expectedCall: input.expectedCall.setting(.string(model)),
            answers: true, operation: input.id, checking: input.checking)))
        let outcome = try FaceActOutcome.reply(reply)
        if let failure = outcome.failure { throw failure }
        guard outcome.accepted, !outcome.unresolved else { return outcome }
        return .init(words: "Chat model saved.", effects: .known, accepted: true, committed: [.init(id: "model", value: .string(model))])
    }
}
