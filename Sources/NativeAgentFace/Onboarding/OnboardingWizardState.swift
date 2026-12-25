import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `OnboardingWizardState.swift` | Local name and progress drafts, the user's name begun from this Mac's account; the Providers face supplies Chat readiness |

@Observable
@MainActor
final class OnboardingWizardState: Identifiable {
    enum Step {
        case page, resume, building, done, error, profileRepair
    }

    let forms = FacePageSession()
    @ObservationIgnored var startupTask: Task<Void, Never>?
    var step: Step = .page
    let appModel: AppModel
    private var savedAgentName: String
    private var savedUserName = OnboardingWizardState.accountName
    var agentName: String {
        get { appModel.editDraft("persona/new/agentName", seed: savedAgentName) }
        set { appModel.setEditDraft(newValue, for: "persona/new/agentName") }
    }
    var personaType: String = "ai"
    var providers: [ProviderInfo] { appModel.providerAccounts }
    var modelOptions: [PartFace.Control.Option] {
        providers.filter { $0.auth_status.eligible }.flatMap { $0.modelOptions(groupByAccount: false) }
    }
    var providersLoading = false
    var savingModel: Bool {
        guard let operation = forms.operation(for: "onboarding.model") else { return false }
        return operation.outcome == nil || operation.checking || operation.outcome?.unresolved == true
    }
    var providerLoadError: String? {
        appModel.providerSettingsIssue
    }
    var providerConnected: Bool {
        chatCanBegin || appModel.providerReadiness == .needsChatModel
    }
    var chatCanBegin: Bool {
        appModel.providerReadiness.chatCanBegin
    }
    var startLabel: String {
        switch appModel.providerReadiness {
        case .needsConnection:
            return OAuthProvider.browser.contains { appModel.signInFlow(for: $0).running } ? "Start" : "Start without an account"
        case .needsChatModel: return modelRequired || savingModel ? "Start" : "Start without Chat"
        case .unavailable: return "Start without Chat"
        case .loading, .ready, .retainedModel: return "Start"
        }
    }
    var retainedModel: String? {
        guard case .retainedModel(let model) = appModel.providerReadiness else { return nil }
        return model
    }
    var modelRequired: Bool {
        appModel.providerReadiness == .needsChatModel && providerLoadError == nil && !modelOptions.isEmpty
    }
    var providerWait: String? {
        if providersLoading { return "Reading your accounts…" }
        if savingModel { return "Saving the Chat model…" }
        if modelRequired { return "Choose a Chat model, then click Use this model." }
        return nil
    }
    func reloadProviders() async {
        guard !providersLoading else { return }
        providersLoading = true
        defer { providersLoading = false }
        await appModel.loadProvidersForChat()
    }
    var userName: String {
        get { appModel.editDraft("persona/new/userName", seed: savedUserName) }
        set { appModel.setEditDraft(newValue, for: "persona/new/userName") }
    }

    func prepareProfileRepair() {
        savedAgentName = ""
        savedUserName = ""
    }

    func releaseNames(agent: String, user: String) {
        savedAgentName = agent
        savedUserName = user
        appModel.clearEditDraft("persona/new/agentName")
        appModel.clearEditDraft("persona/new/userName")
    }
    var abilities: [PartFace.Row] {
        appModel.face.slot(.onboarding).select("abilityOverview", as: OnboardingFace.self) { $0?.abilityOverview ?? [] }
    }
    var copies: [PartFace.Row] {
        appModel.face.slot(.onboarding).select("copies", as: OnboardingFace.self) { $0?.copies ?? [] }
    }
    var errorMessage: String?
    var readFailed = false
    var pendingRecoveryNeedsReset = false
    var isLoading: Bool = false
    var profileRepairOnly = false

    private static let nameSuggestions = ["Aria", "Max", "Ada", "Soren", "Clio", "Zev", "Noa"]
    let suggestedName: String
    static let accountName: String = {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        let given = PersonNameComponentsFormatter().personNameComponents(from: full)?.givenName ?? full
        return [given, full].first { !$0.isEmpty && NativeAgentIdentity.userNameValidationMessage($0) == nil } ?? ""
    }()

    init(_ appModel: AppModel) {
        self.appModel = appModel
        let suggestion = Self.nameSuggestions.randomElement() ?? ""
        suggestedName = suggestion
        savedAgentName = suggestion
    }

    var trimmedAgentName: String { agentName.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedUserName: String { userName.trimmingCharacters(in: .whitespacesAndNewlines) }
}
