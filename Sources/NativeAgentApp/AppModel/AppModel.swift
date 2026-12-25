import BodyRuntime
import Foundation
#if NATIVEAGENT_WIDGET
import WidgetKit
#endif
import AppIntents
import Observation
import SwiftUI
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import MindCore
import ProviderRouting
import SenseCore
import DeskCore
import Darwin
import AppKit
@unsafe @preconcurrency import EventKit
import MacNerves
// Blueprint: | `AppModel.swift` | `AppModel`: Composition and owner-derived UI state |

@MainActor
@Observable
final class AppModel: Sendable {

    let systemToasts = SystemToastCenter.shared
    let backgroundLoopsManager: BackgroundLoopLifetimes = .shared


    var pendingChatBrainSelection: ProviderTurnChoice?
    var chatModel: String {
        get { currentChatBrainSelection?.model ?? "" }
        set { stageChatBrainSelection(model: newValue) }
    }
    var chatReasoningEffort: String {
        get { currentChatBrainSelection?.reasoningEffort ?? "" }
        set { stageChatBrainSelection(reasoningEffort: newValue) }
    }
    var chatFastMode: Bool {
        get { currentChatBrainSelection?.fast == true }
        set { stageChatBrainSelection(fast: newValue) }
    }

    var chatFileAccess: String {
        get { UserDefaults.standard.string(forKey: "chatFileAccess") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "chatFileAccess") }
    }

    @MainActor
    func refreshProviderPresentation() async {
        if case .failed(let detail) = await engine.providers.refreshSettings(refreshCatalog: false, cause: UserFacingError.cause) {
            setFailureStatus(detail, cause: ProviderRoutingError.underlying(detail))
        }
    }

    var isClearingTelegramLogs = false
    var telegramClearLogsOutcome: TelegramClearLogsPresentation.Outcome?
    var activeChatSessionId: String = UserDefaults.standard.string(forKey: "activeChatSessionId") ?? "" {
        didSet {
            if activeChatSessionId.isEmpty { UserDefaults.standard.removeObject(forKey: "activeChatSessionId") }
            else { UserDefaults.standard.set(activeChatSessionId, forKey: "activeChatSessionId") }
        }
    }
    var chatMessages: [ChatMessage] { engine.transcripts.displayedTranscript(for: activeChatSessionId).messages }

    @ObservationIgnored var chatStartup: Task<Bool, Never>?
    var chatStateLoadFailed = false

    var supportDiagnosticsLoading = false
    @ObservationIgnored let engine: NativeAgentEngine
    @ObservationIgnored let face: FaceFeed
    @ObservationIgnored private let displayFrame = DisplayFrame()
    @ObservationIgnored lazy var macChatClient = engine.chatClient(profile: .mac)
    var isSavingChatBrain: Bool { engine.providers.isSavingChatBrain }
    var chatProvider: String { currentChatBrainSelection?.provider ?? "" }
    var statusText: String = "Not checked" {
        didSet { statusCause = nil }
    }
    var statusCause: String?
    var statusForAgent: String {
        UserFacingError.forAgent(statusText, cause: statusCause)
    }

    func setFailureStatus(_ error: Error, action: String) {
        setFailureStatus(UserFacingError.message(error, action: action), cause: error)
    }

    func setFailureStatus(_ line: String, cause error: Error) {
        statusText = line
        statusCause = error.localizedDescription
    }
    var lastRefreshError: String?
    var chatSelectionGeneration = 0

    var chatPersona: String { PersonaSelection.active }
    var agentDisplayName: String { settingsPersonaDisplayName }


    var dreamError: String?

    @ObservationIgnored private var settingsFaceUpdates: SettingsFaceUpdates?

    init() {
        self.engine = .live
        let displayFrame = displayFrame
        face = FaceFeed(source: engine.face, nextFrame: { await displayFrame.next() })
        settingsFaceUpdates = SettingsFaceUpdates(self)
        engine.bindDiagnosticsFace()
        Task { [persona = engine.persona] in
            for await name in Observations({ persona.displayName }) where !name.isEmpty {
                AgentVoice.live = AgentVoice.current(name: name)
                NativeAgentShortcuts.updateAppShortcutParameters()
            }
        }
        engine.bindResidentPresentation(
            memoryProposalsChanged: { [weak self] in
                guard let self else { return }
                NativeAgentNotifications.postMemoryReview(pending: engine.memory.proposals.count, agentName: engine.persona.displayName)
            }
        )
        #if NATIVEAGENT_WIDGET
        if #available(macOS 27, *) {
            WorkStatusPublication.start(engine: engine) {
                WidgetCenter.shared.reloadTimelines(ofKind: NativeAgentWidgetSnapshot.kind)
            }
        }
        #endif
        Task { @MainActor in await self.refreshProviderPresentation() }
    }

    var refreshAllInFlight = false
    var refreshAllQueued = false
    var refreshAllFailureDetails: [String] = []
    var isRecordingRefreshAllFailures = false

    @MainActor
    func decodeLogged<T>(_ label: String, _ fetch: () async throws -> T) async -> T? {
        do {
            return try await fetch()
        } catch {
            recordRefreshFailure(label, error: error)
            return nil
        }
    }

    @MainActor
    func recordRefreshFailure(_ label: String, error: Error) {
        let detail = "\(label): \(error.localizedDescription)"
        print("[NativeAgent] refreshAll/\(detail)")
        guard isRecordingRefreshAllFailures else {
            lastRefreshError = detail
            return
        }
        if !refreshAllFailureDetails.contains(detail) {
            refreshAllFailureDetails.append(detail)
        }
        lastRefreshError = refreshAllFailureDetails.joined(separator: "\n")
    }
}
