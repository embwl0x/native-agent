import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `OnboardingWizardState.swift` | Local name/progress drafts; the Providers face supplies Chat readiness |

@Observable
@MainActor
final class OnboardingWizardState {
    enum Step: Int, CaseIterable {
        case identity = 0
        case provider = 1
        case building = 2
        case done = 3
        case error = 4
        case profileRepair = 5
    }

    static let interactiveStepCount = 2

    let forms = FacePageSession()
    @ObservationIgnored var startupTask: Task<Void, Never>?
    var step: Step = .identity
    weak var draftOwner: AppModel?
    private var savedAgentName: String
    private var savedUserName = ""
    var agentName: String {
        get { draftOwner?.editDraft("persona/new/agentName", seed: savedAgentName) ?? savedAgentName }
        set {
            if let draftOwner { draftOwner.setEditDraft(newValue, for: "persona/new/agentName") }
            else { savedAgentName = newValue }
        }
    }
    var personaType: String = "ai"
    var providers: [ProviderInfo] { draftOwner?.providerAccounts ?? [] }
    var modelOptions: [PartFace.Control.Option] {
        providers.filter { $0.auth_status.eligible }.flatMap { provider in
            provider.offeredModels.map {
                PartFace.Control.Option(id: provider.provider_id + "::" + $0.id, label: provider.display_name + " · " + $0.name)
            }
        }
    }
    var providersLoading = false
    var savingModel: Bool {
        guard let operation = forms.operation(for: "onboarding.model") else { return false }
        return operation.outcome == nil || operation.checking || operation.outcome?.unresolved == true
    }
    var providerLoadError: String? {
        draftOwner?.providerSettingsIssue
    }
    var providerConnected: Bool {
        !providersLoading && (chatCanBegin || draftOwner?.providerReadiness == .needsChatModel)
    }
    var chatCanBegin: Bool {
        !providersLoading && draftOwner?.providerReadiness.chatCanBegin == true
    }
    var retainedModel: String? {
        guard case .retainedModel(let model)? = draftOwner?.providerReadiness else { return nil }
        return model
    }
    var modelRequired: Bool {
        draftOwner?.providerReadiness == .needsChatModel && providerLoadError == nil && !modelOptions.isEmpty
    }
    var providerWait: String? {
        if providersLoading { return "Reading your accounts…" }
        if savingModel { return "Saving the Chat model…" }
        if modelRequired { return "Choose a Chat model, then click Use this model." }
        return nil
    }
    func reloadProviders(refresh: () async -> Bool) async {
        guard !providersLoading else { return }
        providersLoading = true
        defer { providersLoading = false }
        _ = await refresh()
    }
    var userName: String {
        get { draftOwner?.editDraft("persona/new/userName", seed: savedUserName) ?? savedUserName }
        set {
            if let draftOwner { draftOwner.setEditDraft(newValue, for: "persona/new/userName") }
            else { savedUserName = newValue }
        }
    }

    func prepareProfileRepair() {
        savedAgentName = ""
        savedUserName = ""
    }

    func releaseNames(agent: String, user: String) {
        savedAgentName = agent
        savedUserName = user
        draftOwner?.clearEditDraft("persona/new/agentName")
        draftOwner?.clearEditDraft("persona/new/userName")
    }
    var abilities: [PartFace.Row] {
        draftOwner?.face.slot(.onboarding).select("abilityOverview", as: OnboardingFace.self) { $0?.abilityOverview ?? [] } ?? []
    }
    var errorMessage: String?
    var pendingRecoveryNeedsReset = false
    var isLoading: Bool = false
    var profileRepairOnly = false

    private static let nameSuggestions = ["Aria", "Max", "Ada", "Soren", "Clio", "Zev", "Noa"]
    let suggestedName: String

    init() {
        let suggestion = Self.nameSuggestions.randomElement() ?? ""
        suggestedName = suggestion
        savedAgentName = suggestion
    }

    var trimmedAgentName: String { agentName.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedUserName: String { userName.trimmingCharacters(in: .whitespacesAndNewlines) }

    var missingNamesMessage: String? {
        if trimmedUserName.isEmpty && trimmedAgentName.isEmpty {
            return "Enter your name and an agent name."
        }
        if trimmedUserName.isEmpty { return "Enter your name." }
        if trimmedAgentName.isEmpty { return "Enter an agent name." }
        return nil
    }

    var canContinue: Bool {
        switch step {
        case .identity:
            return missingNamesMessage == nil
        case .provider:
            return providerWait == nil
        case .building, .done, .error, .profileRepair:
            return false
        }
    }

    func goBack() {
        guard let previous = Step(rawValue: step.rawValue - 1),
              previous.rawValue >= Step.identity.rawValue else { return }
        step = previous
    }

}
