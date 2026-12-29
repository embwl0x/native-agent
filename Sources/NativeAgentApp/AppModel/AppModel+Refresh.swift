import NativeAgentCore
import NativeAgentShared
import Foundation
import BodyRuntime
import AppIntents
// Blueprint: | `AppModel+Refresh.swift` | `AppModel`, `setIfChanged`, `refreshAll`: Shared refresh reads |

@MainActor
extension AppModel {
    @inline(__always)
    func setIfChanged<V: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<AppModel, V>,
        _ value: V
    ) {
        if self[keyPath: keyPath] != value {
            self[keyPath: keyPath] = value
        }
    }

    func refreshAll() async {
        if refreshAllInFlight {
            refreshAllQueued = true
            return
        }
        refreshAllInFlight = true
        defer {
            isRecordingRefreshAllFailures = false
            refreshAllInFlight = false
            if refreshAllQueued {
                refreshAllQueued = false
                Task { @MainActor in
                    await self.refreshAll()
                }
            }
        }

        refreshAllFailureDetails.removeAll(keepingCapacity: true)
        isRecordingRefreshAllFailures = true
        setIfChanged(\.lastRefreshError, nil)
        await engine.doctor.refreshHealth()

        _ = await decodeLogged("getRuns") { try await engine.runs.refresh(dataRoot: engine.dataRoot) }
        _ = await decodeLogged("getActivity") { try await engine.doctor.refreshActivity() }
        _ = await decodeLogged("getMemories") {
            try await engine.memory.refreshMemories()
        }
        _ = await decodeLogged("getPersonality", { try await engine.persona.loadProfile() })
        _ = await decodeLogged("getPersonalityDocs", { try await engine.persona.loadDocuments() })
        _ = await decodeLogged("getTools") { try await engine.tools.listAuthored() }
        for gap in await engine.waiting.refresh().face.unavailable {
            recordRefreshFailure("waiting", error: ToolFailureError(gap, effects: .none, owner: "waiting"))
        }
        await engine.memory.loadGraph()
        for failure in await engine.tools.refreshNativePower() { recordRefreshFailure(failure.label, error: failure.error) }
        for failure in await engine.memory.refreshStatuses() { recordRefreshFailure(failure.label, error: failure.error) }
        let connectors = await engine.connectors.refreshActions(includingAccounts: true)
        if case .failure(let error) = connectors.actions { recordRefreshFailure("getConnectorActions", error: error) }
        for failure in await engine.doctor.refreshHardening() { recordRefreshFailure(failure.label, error: failure.error) }
        _ = await decodeLogged("getTrustPolicy") { try await engine.trust.load() }
        if case .failure(let error) = connectors.accounts { recordRefreshFailure("getConnectors", error: error) }
        _ = await decodeLogged("getWorkspaces") { try await engine.connectors.refreshWorkspaces() }
        _ = await decodeLogged("getWatchdog") { await engine.doctor.refreshWatchdog(manager: backgroundLoopsManager) }
        if let detail = await engine.desk.timesFeed().failureDetail {
            recordRefreshFailure("getClockTimes", error: RuntimeReadError.unreadableFeed(detail))
        }
        _ = await decodeLogged("getTelegramStatus") { try await engine.telegram.refresh(manager: backgroundLoopsManager) }
        await loadProvidersForChat()
        if let detail = engine.providers.settings?.catalogError {
            recordRefreshFailure("getModelCatalog", error: RuntimeReadError.unreadableFeed(detail))
        }
        await reloadChatState()
        _ = await decodeLogged("getConfig", { try await RuntimeReadouts.configuration(engine: engine) })
        let healthStatus: String
        switch engine.doctor.health?.reachable {
        case true?: healthStatus = "I'm online"
        case false?: healthStatus = "I'm unavailable"
        case nil: healthStatus = "My connection status is unknown"
        }
        setIfChanged(\.statusText, healthStatus)
    }
}
