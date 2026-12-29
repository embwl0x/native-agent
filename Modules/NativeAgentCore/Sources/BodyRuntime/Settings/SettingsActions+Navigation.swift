import Foundation
import PersistenceCore
// Blueprint: | `SettingsActions+Navigation.swift` | Settings navigation labels from the canonical registry with off-main discovery |

extension SettingsActions {
    public struct Navigation: Sendable {
        public let id: String
        public let label: String
        public let page: String
        public let tab: String?
    }

    @MainActor public static func navigation(host: any QuietLowerOnlySettingsHost) async -> (rows: [Navigation], issues: [String]) {
        let (dynamic, issues) = await dynamicRows(host, includeInactivePause: false)
        let rows = staticRows + dynamic + host.platformSettings
        return (rows.map { Navigation(id: $0.id, label: $0.label, page: $0.shownOn ?? $0.page, tab: $0.tab) }, issues)
    }

    @MainActor static func dynamicRows(_ host: any SettingsHost, includeInactivePause: Bool) async -> ([QuietSetting], [String]) {
        let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        var rows: [QuietSetting] = []
        var issues: [String] = []
        do { rows = botRows(try await bots(root), includeInactivePause: includeInactivePause) }
        catch { issues.append("Bot schedules: " + error.localizedDescription) }
        let peers: [AgentPeerContact]
        do { peers = try await connectedPeers(root) }
        catch {
            issues.append("Connected agents: " + error.localizedDescription)
            peers = []
        }
        rows += host.lowerOnlyRows(forPage: nil, connectedPeers: peers)
        return (rows, issues)
    }

    @concurrent static func connectedPeers(_ root: URL) async throws -> [AgentPeerContact] {
        try AgentPeerStore(dataRoot: root).list()
    }

    @concurrent private static func bots(_ root: URL) async throws -> [BotDefinition] {
        try BotDefinitionStore(dataRoot: root).list()
    }
}
