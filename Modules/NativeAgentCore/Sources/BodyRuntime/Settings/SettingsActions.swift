import Foundation
import PersistenceCore
// Blueprint: | `SettingsActions.swift` | Ordered catalog assembly and lookup |

public enum SettingsActions {

    static let staticRows: [QuietSetting] = {
        var rows: [QuietSetting] = []
        appendAuthorityRows(into: &rows)
        appendPlatformRows(into: &rows)

        return rows
    }()

    @MainActor
    public static func defaultsKeys(host: any SettingsHost) -> [String] {
        (staticRows + host.platformSettings).filter { $0.page == "settings" }.compactMap(\.defaultsKey)
    }

    @MainActor
    public static func all(host: (any SettingsHost)?) throws -> [QuietSetting] {
        try staticRows + botRows(host) + (host?.lowerOnlyRows(forPage: nil) ?? []) + (host?.platformSettings ?? [])
    }

    @MainActor
    public static func settings(forPage page: String, host: (any SettingsHost)?) throws -> [QuietSetting] {
        let belongs: (QuietSetting) -> Bool = { setting in
            guard setting.id != "providers.routing_repair" else { return false }
            return setting.page == page || (setting.page == "trust" && setting.id == "trust.mac_integration_\(page)")
                || (page == "memories" && setting.id == "providers.memory_and_mind_model")
        }
        return try staticRows.filter(belongs)
            + (page == "bots" ? botRows(host, snapshot: true) : [])
            + (host?.lowerOnlyRows(forPage: page) ?? []).filter(belongs)
            + (host?.platformSettings ?? []).filter(belongs)
    }

    @MainActor
    public static func setting(id: String, host: (any SettingsHost)?) async throws -> QuietSetting? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("phone.") { return try await host?.phoneSetting(id: key) }
        let fixed = staticRows + (host?.platformSettings ?? [])
        if let setting = fixed.first(where: { $0.id.lowercased() == key }) { return setting }
        if key.hasPrefix("bots.") {
            return try botRows(host, includeInactivePause: true).first { $0.id.lowercased() == key }
        }
        guard let host else { return fixed.first { $0.label.lowercased() == key } }
        let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        if key.hasPrefix("trust.agent_elevation_") || key.hasPrefix("agent.reads_desk_") {
            let peers = try await connectedPeers(root)
            return host.lowerOnlyRows(forPage: nil, connectedPeers: peers).first { $0.id.lowercased() == key }
        }
        let lower = host.lowerOnlyRows(forPage: nil, connectedPeers: [])
        if let setting = lower.first(where: { $0.id.lowercased() == key }) { return setting }
        if let setting = fixed.first(where: { $0.label.lowercased() == key }) { return setting }
        let (rows, issues) = await dynamicRows(host, includeInactivePause: true)
        if let setting = rows.first(where: { $0.label.lowercased() == key }) { return setting }
        if !issues.isEmpty { throw QuietSettingError.unavailable(issues.joined(separator: " ")) }
        return nil
    }
}
