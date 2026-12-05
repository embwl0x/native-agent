import Foundation
// Blueprint: | `QuietSettings.swift` | Ordered catalog assembly and lookup |

public enum QuietSettings {

    static let staticRows: [QuietSetting] = {
        var rows: [QuietSetting] = []
        appendAuthorityRows(into: &rows)
        appendPlatformRows(into: &rows)

        return rows
    }()

    /// Preference invalidation uses the keys declared beside the registry readers, never a second list of settings.
    @MainActor
    public static func defaultsKeys(host: any QuietSettingsHost) -> [String] {
        (staticRows + host.platformSettings).filter { $0.page == "settings" }.compactMap(\.defaultsKey)
    }

    @MainActor
    public static func all(host: (any QuietSettingsHost)?) throws -> [QuietSetting] {
        try staticRows + botRows(host) + (host?.lowerOnlyRows(forPage: nil) ?? []) + (host?.platformSettings ?? [])
    }

    @MainActor
    public static func settings(forPage page: String, host: (any QuietSettingsHost)?) throws -> [QuietSetting] {
        let belongs: (QuietSetting) -> Bool = { setting in
            // The reconstruction input contains preserved bytes. It is available by explicit setting.get.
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
    public static func setting(id: String, host: (any QuietSettingsHost)?) async throws -> QuietSetting? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.hasPrefix("phone.") { return try await host?.phoneSetting(id: key) }
        let fixed = staticRows + (host?.platformSettings ?? [])
        if let setting = fixed.first(where: { $0.id.lowercased() == key }) { return setting }
        let lower = try host?.lowerOnlyRows(forPage: nil) ?? []
        if !key.hasPrefix("bots.") {
            if let setting = lower.first(where: { $0.id.lowercased() == key }) { return setting }
            if let setting = fixed.first(where: { $0.label.lowercased() == key }) { return setting }
        }
        let rows = try fixed + botRows(host) + lower
        return rows.first { $0.id.lowercased() == key }
            ?? rows.first { $0.label.lowercased() == key }
    }
}
