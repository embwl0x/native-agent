import Foundation
import PersistenceCore
import DeskCore
import ProviderRouting
import BodyRuntime
import NativeAgentCore
import SwiftUI
import NativeAgentShared
import SenseCore
import MindCore
import MacNerves
import AppIntents
import Observation
import AppKit
import UniformTypeIdentifiers
// Blueprint: | `QuietComposerCommands+Presentation.swift` | Quiet composer command port, checked routing projection and mounted-page effects |

extension QuietComposerCommands {
    static let tabs: [String: (page: SidebarItem, tab: String)] = [
        "knowledge": (.memories, "knowledge"), "dreams": (.personality, "dreams"),
        "cognition": (.diagnostics, "Cognition"), "inspector": (.diagnostics, "Inspector"),
    ]

    @MainActor
    struct Routing {
        let appModel: AppModel
        let sessionID: String
        let suppliedPresentation: ProviderComposerPresentation?
        init(appModel: AppModel, sessionID: String? = nil, presentation: ProviderComposerPresentation? = nil) {
            self.appModel = appModel; self.sessionID = sessionID ?? appModel.activeChatSessionId
            suppliedPresentation = presentation
        }
    }
}

extension AppModel: QuietComposerCommandPort {
    var quietComposerProviderGroups: [(id: String, provider: String, models: [ModelCatalogItem])] {
        QuietComposerCommands.Routing(appModel: self).providerGroups.map { ($0.id, $0.provider, $0.models) }
    }
    var quietComposerEfforts: [ReasoningEffortOption] { QuietComposerCommands.Routing(appModel: self).residentPresentation?.efforts ?? [] }
    var quietComposerSupportsFast: Bool { QuietComposerCommands.Routing(appModel: self).residentPresentation?.supportsFast == true }
    func quietComposerPresentation(verb: String) async -> QuietComposerOutcome {
        do {
            _ = try BodyFacePresentation.current(model: self)
            switch verb {
            case "show_browser":
                BrowserWindowController.shared.showWindow()
                return .done("Window > Browser", "The browser window is in front.")
            case "check_updates":
                let check = await UpdateController.shared.probeForUpdate()
                return check.refusal.map { .refuse("Check for updates", $0.reason, $0.detail) }
                    ?? .done("Check for updates", check.detail, changed: false)
            default: return .refuse(verb, "presentation_unavailable", "This presentation has no window owner.")
            }
        } catch { return .refuse(verb, "window_unavailable", error.localizedDescription) }
    }
    func selectQuietComposerModel(_ model: ModelCatalogItem, provider: String) -> Task<String?, Never>? {
        QuietComposerCommands.Routing(appModel: self).select(model: model, provider: provider)
    }
    func saveQuietChatBrain() async -> (succeeded: Bool, agentMessage: String, reasoningEffort: String) {
        let result = await saveChatBrainDefaults()
        switch result {
        case .failed: return (false, result.agentMessage, chatReasoningEffort)
        case .saved(let selection), .unchanged(let selection): return (true, result.agentMessage, selection.reasoningEffort)
        }
    }
    func startQuietSpeech(_ text: String) async -> String? {
        let voice = VoiceOutputController.sharedMessagePlayback
        voice.speak(ownerID: "agent.speak", dataRoot: engine.dataRoot, policy: { [engine] in
            if let policy = engine.trust.policy { return policy }
            return try await engine.trust.load()
        }, text: { text })
        await voice.untilSounding(ownerID: "agent.speak")
        return voice.failure(ownerID: "agent.speak")
    }
    func writeQuietScratch(key: String, value: String, sessionId: String) async -> (succeeded: Bool, agentMessage: String) {
        let result = await writeScratch(key: key, value: value, sessionId: sessionId)
        return (result.succeeded, result.agentMessage)
    }
    func quietComposerState(sessionID: String, draft: String, attachments: [String], onScreen: Bool, openCard: String?,
                            paneRows: [String]) async -> ComposerState {
        let projection = await engine.providers.refreshSession(sessionID)
        let routing = QuietComposerCommands.Routing(appModel: self, sessionID: sessionID, presentation: projection.controls)
        let status = sessionID.isEmpty ? nil : projection.context
        return ComposerState(
            sessionID: sessionID, draft: draft, attachments: attachments, busy: ChatSessionCommands.isRunning(sessionID, self), onScreen: onScreen,
            openCard: openCard, provider: routing.routeChoice?.provider ?? "", model: routing.routeChoice?.model ?? "", modelWord: routing.modelWord,
            think: routing.routeChoice?.reasoningEffort ?? "", thinkWord: routing.effortWord, thinkChoices: routing.efforts.map(\.id),
            fast: routing.fastIsOn, trustWord: routing.trustWord, persona: chatPersona,
            contextPercent: status.flatMap { Int(exactly: ContextFillPresentation.usage($0).percent.rounded()) },
            contextUsedTokens: status?.used_tokens, contextBudgetTokens: status?.budget, contextMeasurementSource: status?.context_mode,
            paneRows: paneRows)
    }
}

extension QuietComposerCommands.Routing {
    var presentation: ProviderComposerPresentation? {
        let sessionID = sessionID
        let posted = suppliedPresentation ?? appModel.face.slot(.settings).select("providers.composer.\(sessionID)", as: SettingsFace.self) {
            $0?.providers.sessions[sessionID]?.controls
        }
        guard var value = posted else { return nil }
        if value.contract == nil, let pending = appModel.pendingChatBrainSelection { value.choice = pending }
        return value
    }
    var residentPresentation: ProviderComposerPresentation? { presentation.flatMap { $0.contract == nil ? $0 : nil } }
    var routeChoice: ProviderTurnChoice? { presentation?.choice }
    var botContract: ProviderHelperPresentation? { presentation?.contract }
    var isBotConversation: Bool { botContract != nil }
    var providerGroups: [ChatComposerModelGroup] { residentPresentation?.providerGroups ?? [] }
    var efforts: [ReasoningEffortOption] { presentation?.efforts ?? [] }


    var modelWord: String {
        guard let presentation else { return "Reading model…" }
        if let contract = presentation.contract { return contract.model ?? "Bot model" }
        guard let choice = presentation.choice, !choice.model.isEmpty else { return "Choose model" }
        return presentation.selectedModel?.displayName ?? choice.model
    }

    func effortLabel(_ effort: String) -> String {
        efforts.first { $0.id == effort }?.label
            ?? (effort.isEmpty ? "Thinking" : (effort == "xhigh" ? "XHigh" : effort.capitalized))
    }

    var effortWord: String {
        guard presentation != nil else { return "Reading thinking…" }
        if isBotConversation, routeChoice?.reasoningEffort == nil { return "Bot thinking" }
        if presentation?.selectedModel?.supportedReasoningEfforts == [] { return "Thinking not configurable" }
        guard !efforts.isEmpty else { return "Thinking unavailable" }
        return effortLabel(routeChoice?.reasoningEffort ?? "")
    }

    var fastIsOn: Bool { presentation?.fastIsOn == true }

    var trustWord: String {
        appModel.face.slot(.settings).select("trust.word", as: SettingsFace.self) { $0?.trust.word } ?? "Trust unavailable"
    }



    @discardableResult
    func select(model: ModelCatalogItem, provider: String) -> Task<String?, Never>? {
        guard residentPresentation != nil else {
            return Task { "This conversation's model controls are unavailable. Open Providers or Helpers." }
        }
        guard !appModel.isSavingChatBrain else { return nil }
        guard model.supportedReasoningEfforts != nil else {
            return Task { "This model's thinking choices are unavailable. Reload Providers before choosing it." }
        }
        let choice = ProviderTurnChoice(
            provider: provider, model: model.id,
            reasoningEffort: appModel.chatReasoningEffort, fast: appModel.chatFastMode
        )

        let generation = appModel.enqueueChatBrainDefaultsSave(choice)
        return Task { @MainActor in
            guard let generation else { return nil }
            let result = await appModel.engine.providers.awaitChatBrainSave(generation: generation)
            if case .failed = result { return result.agentMessage }
            return nil
        }
    }


}
