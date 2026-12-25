import AppKit
import BodyRuntime
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AppInlineInteractionPlatformPort.swift` | Mac permission and native service port for inline interactions |

@MainActor
struct AppInlineInteractionPlatformPort: InlineInteractionPlatformPort {
    let engine: @Sendable () throws -> NativeAgentEngine

    nonisolated init(engine: @escaping @Sendable () throws -> NativeAgentEngine) { self.engine = engine }

    func startLocalTurn(_ prompt: String, sessionID: String, hideUserBubble: Bool, turn: Turn, inHand: InHand?) async throws -> Bool {
        let owner = try engine()
        guard let appModel = ApplicationLifetime.shared.appModel, appModel.engine === owner else {
            throw NSError(domain: "InteractionCard", code: 2,
                userInfo: [NSLocalizedDescriptionKey: "The request could not continue: no turn starter is available."])
        }
        let envelope = turn.envelope
        var origin = ChatMessageOrigin(surface: envelope?.surface ?? "chat", agent: envelope?.agent)
        origin.peerSources = turn.peerSteering?.checkpointSources ?? []
        origin.elevatedPeerSources = turn.peerSteering?.elevatedSources ?? []
        let started = await appModel.startChatTurn(
            prompt, attachments: [], sessionId: sessionID, hideUserBubble: hideUserBubble,
            requireActiveSession: false, origin: origin, parent: turn, inHand: inHand, cardAnswer: true
        )
        if !hideUserBubble { appModel.publishConversationAnchor(for: started.acceptance) }
        switch started.acceptance {
        case .accepted: return true
        case .rejected(let message):
            throw NSError(domain: "InteractionCard", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    func interactionControls() -> (any InlineInteractionControlPort)? {
        guard let owner = try? engine(), let model = ApplicationLifetime.shared.appModel, model.engine === owner else { return nil }
        return AppInlineInteractionControlPort(appModel: model)
    }

    func mailReadiness(check: Bool) async -> (status: String, word: String, next: String?) {
        do { return try await engine().macIntegration.mailReadiness(check: check) }
        catch { return ("unavailable", error.localizedDescription, nil) }
    }

    func chromeConnectionStatus() async throws -> (enabled: Bool, connected: Bool) {
        let owner = try engine()
        let status = await owner.chrome.setupConnectionStatus(context: .init(dataRoot: owner.dataRoot))
        return (status.enabled, status.state == .connected)
    }

    var chromeSteps: String { InlineCards.chromeSteps }

    func connectorRecords() async throws -> [InlineInteractionConnectorStatus] {
        try await engine().connectors.refresh().get().map {
            (id: $0.id, authState: $0.authState, healthStatus: $0.healthStatus)
        }
    }

    func providers() async throws -> [InlineInteractionProviderStatus] {
        try await engine().providers.list().providers.map {
            (providerID: $0.provider_id, displayName: $0.display_name,
             authState: $0.auth_status.state, eligible: $0.auth_status.eligible, defaultModel: $0.default_model,
             firstModel: $0.offeredModels.first?.id)
        }
    }
}

extension AppInlineInteractionPlatformPort {
    var canPresentPermissions: Bool { SystemPermissionPreflight.activationProblem() == nil }

    func permissionChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let center = NSWorkspace.shared.notificationCenter
            nonisolated(unsafe) let active = center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard PersonOnlyWindows.isOwnProcess(app?.pid) else { return }
                continuation.yield(())
            }
            nonisolated(unsafe) let changed = NotificationCenter.default.observeSynchronously(
                for: MacIntegrationPermissionStore.DidChange.self, queue: .main
            ) { continuation.yield(()) }
            nonisolated(unsafe) let linked = NotificationCenter.default.observeSynchronously(
                for: BrowserConnectionMirror.DidChange.self, queue: .main
            ) { if BrowserConnectionMirror.connected == true { continuation.yield(()) } }
            nonisolated(unsafe) let quit = center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == "com.apple.systempreferences" else { return }
                continuation.yield(())
            }
            continuation.onTermination = { _ in
                unsafe center.removeObserver(active)
                unsafe NotificationCenter.default.removeObserver(changed)
                unsafe NotificationCenter.default.removeObserver(linked)
                unsafe center.removeObserver(quit)
            }
            continuation.yield(())
        }
    }

    func askMacOSForCard(_ ids: [String], mode: InlineInteraction.AccessMode?, passed: Set<String>, setup: Bool) async throws -> PermissionStep {
        try await SystemPermissionPreflight.requestMacOSAccess(ids, mode: mode, passed: passed, setup: setup)
    }

    func writeInteractionSnapshots() async {
        do { try await engine().deviceSync?.engine.writeSnapshots() }
        catch { ModuleLog.app("[interaction-notification] snapshot unavailable: %@", error.localizedDescription) }
    }

    func openInteractionCards() async throws -> [(id: String, sessionID: String)] {
        let reads = try await ForPerson.at(engine().dataRoot).inbox()
        var cards: [(id: String, sessionID: String)] = []
        for row in reads {
            guard row.id.hasPrefix("interaction:"), ["unread", "read"].contains(row.status) else { continue }
            do {
                let pointer = try InlineInteractionDelivery.Pointer(item: row)
                cards.append((id: pointer.interactionID, sessionID: pointer.sessionID))
            } catch { ModuleLog.app("[interaction-notification] card %@ unavailable: %@", row.id, error.localizedDescription) }
        }
        return cards
    }

    func refreshInteractionInbox() async {
        do {
            try await engine().waiting.refresh()
        } catch {
            ModuleLog.app("[interaction-notification] inbox refresh failed: %@", error.localizedDescription)
        }
    }

}
