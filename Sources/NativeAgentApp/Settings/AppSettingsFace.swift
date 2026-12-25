import AppKit
import BodyRuntime
import Foundation
import NativeAgentCore
import NativeAgentShared
import Observation
import PersistenceCore
// Blueprint: | `AppSettingsFace.swift` | Settings rows only the Mac app can read (the updater, data reference, build identity, the shortcuts macOS would not register) and their verbs |

extension AppQuietSettingsHost: SettingsFaceHost {
    var settingsKeys: (summon: String, refused: [String: String]) { (GlobalHotkey.keys, Self.refusedKeys) }

    static var refusedKeys: [String: String] {
        ["settings.global_hotkey": GlobalHotkey.shared.refused, "settings.shotgun_shortcut": ShotgunController.shared.shortcutTaken?.title,
         "settings.what_is_this_shortcut": PointerAsk.shared.refused].compactMapValues { $0 }
    }

    func settingsAppRows() -> (update: PartFace.Row, about: [PartFace.Row]) {
        let updater = UpdateController.shared
        let mac = ["mac"]
        return (.init(id: "updates", title: "Updates", detail: updater.settingsDetail,
                      actions: updater.isChecking ? nil : [.init(id: "check-updates", label: updater.settingsTitle,
                                                          doors: mac, call: .init("settings.update"))]),
                [.init(id: "data-limits", title: "Data limits", detail: "What the app keeps and for how long.",
                       actions: [.init(id: "show-data-limits", label: "Show data limits", doors: mac, call: .init("settings.data_limits"))]),
                 .init(id: "about", title: "About", value: "NativeAgent " + String(NativeAgentBuildIdentity.current.version.prefix(while: { $0 != "-" })),
                       actions: [.init(id: "copy-build-identity", label: "Copy build identity", doors: mac,
                                       call: .init("settings.copy_build_identity"))])])
    }

    static func settingsMacVerb(_ verb: String) -> (ok: Bool, detail: String, fields: [String: JSONValue])? {
        switch verb {
        case "settings_update":
            let updater = UpdateController.shared
            guard !updater.isChecking else {
                return (false, "An update check is already in progress. Wait for it to finish.", [:])
            }
            updater.checkForUpdates()
            return (true, "Opened the software update control.", [:])
        case "settings_data_limits":
            guard let url = Bundle.main.url(forResource: "data-bounds", withExtension: "md", subdirectory: "docs") else {
                return (false, "The data-limits reference is missing from this copy of NativeAgent.", [:])
            }
            guard NSWorkspace.shared.open(url) else {
                return (false, "macOS could not open the data-limits reference in the installed app bundle.", [:])
            }
            return (true, "Opened data limits on the Mac.", [:])
        case "settings_copy_build_identity":
            guard MacClipboard.copy(settingsBuildIdentity) else { return (false, MacClipboard.copyFailure, [:]) }
            return (true, "Copied the running build identity on the Mac.", [:])
        case "settings_default_look":
            for key in [AppearanceController.preferenceKey, HazeColor.key] { UserDefaults.standard.removeObject(forKey: key) }
            return (true, "Back to my default look: dark, with a \(HazeColor.defaultValue.rawValue) haze.", [:])
        default: return nil
        }
    }

    nonisolated static var settingsBuildIdentity: String {
        let identity = NativeAgentBuildIdentity.current
        if identity.unavailableReason != nil { return identity.description }
        var line = "NativeAgent " + identity.version
        var parts: [String] = []
        if let revision = identity.sourceRevision, !revision.isEmpty { parts.append(String(revision.prefix(7))) }
        if identity.sourceDirty == true { parts.append("modified") }
        if !parts.isEmpty { line += " (" + parts.joined(separator: ", ") + ")" }
        if identity.build != identity.version { line += " build " + identity.build }
        return line
    }
}

@MainActor
final class SettingsFaceUpdates {
    private let task: Task<Void, Never>
    private let preferences: Task<Void, Never>

    private struct Reading: Equatable {
        let updates: SoftwareUpdateSettingsFace.Source
        let canCheck: Bool
        let automatic: Bool
        let failure: String?
    }

    init(_ appModel: AppModel) {
        let changes = Observations { [weak appModel] in appModel.map { _ in Self.read() } }
        task = Task { [weak appModel] in
            var previous: (app: Reading, refused: [String: String])?
            for await reading in changes {
                guard !Task.isCancelled, let reading else { return }
                if previous?.app.updates != reading.app.updates {
                    appModel?.engine.settingsFeed.updateUpdates(reading.app.updates)
                }
                let taken = previous?.refused != reading.refused, app = previous?.app != reading.app
                previous = reading
                if taken { await appModel?.engine.pages.changed(page: "settings", part: "shortcuts") }
                if app { await appModel?.engine.pages.changed(page: "settings", part: "app") }
            }
        }
        let keys = SettingsActions.defaultsKeys(host: AppQuietSettingsHost(appModel))
        preferences = Task { [engine = appModel.engine] in
            let changes = EventDeadlinePhysiology.storeAndFileEvents(paths: [], notifications: [UserDefaults.didChangeNotification])
            await BodySettingsPreferences.publishPreferences(engine: engine, keys: keys)
            for await _ in changes {
                guard !Task.isCancelled else { return }
                await BodySettingsPreferences.publishPreferences(engine: engine, keys: keys)
            }
        }
    }

    deinit { task.cancel(); preferences.cancel() }

    private static func read() -> (app: Reading, refused: [String: String]) {
        let updater = UpdateController.shared
        return (Reading(updates: updater.settingsFeedSource, canCheck: updater.status.canCheckForUpdates,
                       automatic: updater.status.automaticChecksEnabled, failure: updater.status.noticeFailure),
                AppQuietSettingsHost.refusedKeys)
    }
}
