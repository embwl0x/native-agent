import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `QuietSettings+RowBuilders.swift` | Checked setting constructors and write operations |

extension QuietSettings {
    /// Use the page's @AppStorage key and store so writes update the live UI.
    static func defaultsBool(
        id: String, page: String, label: String, key: String,
        defaultOn: Bool = false, note: String = ""
    ) -> QuietSetting {
        QuietSetting(
            id: id, page: page, label: label, kind: .boolean, note: note,
            read: { _ in
                let store = UserDefaults.standard
                guard let saved = store.object(forKey: key) else { return .bool(defaultOn) }
                guard let enabled = saved as? Bool else {
                    throw QuietSettingError.unavailable("\(label)'s saved preference \(key) is not a Boolean. Repair this switch on its Settings page.")
                }
                return .bool(enabled)
            },
            write: { _, value, context in
                UserDefaults.standard.set(try boolValue(value, label), forKey: key)
                if key == "voiceAutoRead" {
                    NotificationCenter.default.post(TrustVoicePreferenceDidChange())
                }
            }
        ).watchingDefaults(key)
    }

    /// Live switches require the page's setter to persist and notify the runtime; the page and reader share the default.
    static func liveBool(
        id: String, page: String, label: String, key: String, defaultOn: Bool,
        note: String = "",
        apply: @escaping @MainActor @Sendable (any QuietSettingsHost, Bool, QuietSettingWrite) async throws -> Void
    ) -> QuietSetting {
        QuietSetting(
            id: id, page: page, label: label, kind: .boolean, note: note,
            read: { _ in .bool(storedBool(key, defaultOn)) },
            write: { appModel, value, context in try await apply(appModel, try boolValue(value, label), context) }
        ).watchingDefaults(key)
    }

    static func storedBool(_ key: String, _ defaultOn: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultOn
    }

    /// Inner-life lanes cannot run while their enclosing inner life is off.
    static func cognitionLane(
        id: String, page: String = "settings", label: String, key: String, defaultOn: Bool,
        lane: QuietCognitionLane
    ) -> QuietSetting {
        liveBool(
            id: id, page: page, label: label, key: key, defaultOn: defaultOn,
            note: "Part of my inner life, so it runs only while that is on.",
            apply: { appModel, enabled, context in
                if enabled, !storedBool("cognitiveSubstrateEnabled", true) {
                    throw QuietSettingError.unavailable(
                        "\(label) runs inside the inner life, which is off. Turn on settings.inner_life first.")
                }
                await appModel.setCognitionLane(lane, enabled: enabled)
            }
        ).ownedByMind()
    }

    @MainActor
    static func saveMemoryPolicy(
        _ appModel: any QuietSettingsHost, _ label: String,
        field: String, enabled: Bool,
        expecting expected: KeyPath<TrustMemoryPolicy, Bool>
    ) async throws {
        let saved = try await TrustPolicyToolWriter.applyTrustPolicyPatch(
            body: ["memoryPolicy": [field: enabled]],
            dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot())
        appModel.applySavedTrustPolicy(saved, status: "Memory policy saved")
        guard saved.memoryPolicy?[keyPath: expected] == enabled else {
            throw QuietSettingError.unavailable(
                "\(label) was not saved: the memory policy write did not take. Check \(AppToolExecutor.doorDoctor), then try again.")
        }
    }

    /// Notifications use the page's shipped-on unset default; unreadable policy remains nil.
    @MainActor
    static func notificationsMasterOn(_ appModel: any QuietSettingsHost) async -> Bool? {
        let root = appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()
        guard let raw = try? await SwiftNativeTrustCenter(dataRoot: root).loadTrustPolicyChecked() else {
            return nil
        }
        if case .object(let inbox)? = raw["inboxPolicy"], case .bool(let enabled)? = inbox["enabled"] {
            return enabled
        }
        return true
    }

    static func posture(
        id: String, label: String, note: String = "",
        read: @escaping @MainActor @Sendable (any QuietSettingsHost) async -> JSONValue
    ) -> QuietSetting {
        QuietSetting(
            id: id, page: "trust", label: label, kind: .text,
            note: note, ownerOnly: true, read: read
        )
    }

    static func postureEdit(
        id: String, label: String, kind: QuietSetting.Kind, choices: [String] = [],
        note: String = "",
        raises: @escaping @MainActor @Sendable (any QuietSettingsHost, JSONValue, JSONValue) -> Bool = { _, current, wanted in
            wanted == .bool(true) && current != .bool(true)
        },
        read: @escaping @MainActor @Sendable (any QuietSettingsHost) async -> JSONValue,
        write: @escaping @MainActor @Sendable (any QuietSettingsHost, JSONValue, QuietSettingWrite) async throws -> Void
    ) -> QuietSetting {
        let users: @MainActor @Sendable (any QuietSettingsHost, JSONValue, Turn) async -> QuietSettingError? = { host, value, turn in
            raises(host, await read(host), value) ? await usersCall("Changing \(label) to \(value.scalarText ?? "that")", "Trust → \(label)", setting: id,
                value: value, dataRoot: host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn) : nil
        }
        return QuietSetting(
            id: id, page: "trust", label: label, kind: kind, choices: choices,
            note: note, read: read,
            write: { host, value, context in
                if let refused = await users(host, value, context.turn) { throw refused }
                try await write(host, value, context)
            },
            check: { host, value, turn in await users(host, value, turn) }
        )
    }


    static func macControlVerb(
        id: String, label: String, field: String,
        get: @escaping @Sendable (MacControlPolicyWireSnapshot) -> Bool
    ) -> QuietSetting {
        macControlVerbRow(id: id, label: label, field: field, get: get).onTab("mac")
    }

    private static func macControlVerbRow(
        id: String, label: String, field: String,
        get: @escaping @Sendable (MacControlPolicyWireSnapshot) -> Bool
    ) -> QuietSetting {
        postureEdit(
            id: "trust.mac_control_\(id)", label: label, kind: .boolean,
            note: "Part of the Mac control policy. Turning it on turns Mac control on with it; turning it off changes only this switch.",
            // Turning a verb on turns the master on with it, so it widens reach unless both are on already.
            raises: { host, current, wanted in
                wanted == .bool(true) && !(current == .bool(true) && host.trustPolicy?.macControlPolicy?.enabled == true)
            },
            read: { appModel in .bool((appModel.trustPolicy?.macControlPolicy).map(get) ?? false) },
            write: { appModel, value, context in
                let enabled = try boolValue(value, label)
                let policy = try loadedTrustPolicy(appModel, label)
                guard policy.macControlPolicy != nil else {
                    throw QuietSettingError.unavailable(
                        "The Trust policy carries no Mac control block, so \(label.lowercased()) "
                        + "cannot be changed.")
                }
                let setting = "trust.mac_control_\(id)"
                let raise = await usersCall("Turning \(label) on", "Trust → Mac → \(label)", setting: setting, value: value,
                                            dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: context.turn)
                try await saveMacControl(appModel, field: field, enabled: enabled, label, guardedByLockedPolicy: { locked in
                    let policy = locked["macControlPolicy"]?.objectValue
                    if enabled, let raise, policy?["enabled"] != .bool(true) || policy?[field] != .bool(true) { throw raise }
                })
            }
        )
    }

    @MainActor
    static func saveMacControl(
        _ appModel: any QuietSettingsHost, field: String, enabled: Bool, _ label: String,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)?
    ) async throws {
        var block: [String: Any] = [field: enabled]
        if enabled, field != "enabled" { block["enabled"] = true }
        do {
            let saved = try await TrustPolicyToolWriter.applyTrustPolicyPatch(
                body: ["macControlPolicy": block],
                dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(),
                guardedByLockedPolicy: guardedByLockedPolicy)
            guard saved.macControlPolicy != nil else {
                throw QuietSettingError.unavailable(
                    "\(label) saved without a readable Mac control block, so nothing can be "
                    + "claimed about it.")
            }
            appModel.applySavedTrustPolicy(saved, status: "Mac Control policy saved")
        } catch let error as QuietSettingError {
            throw error
        } catch {
            throw QuietSettingError.unavailable(
                "\(label) was not saved: \(error.localizedDescription)")
        }
    }
}
