import MindCore
import ProviderRouting
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `SettingsActions+RowBuilders.swift` | Checked setting constructors and write operations |

extension SettingsActions {
    static func defaultsBool(
        id: String, page: String, label: String, key: String,
        defaultOn: Bool = false, note: String = ""
    ) -> QuietSetting {
        QuietSetting(
            id: id, page: page, label: label, kind: .boolean, note: note,
            read: { _ in .bool(try checkedBool(key, defaultOn, label: label)) },
            write: { _, value, context in
                UserDefaults.standard.set(try boolValue(value, label), forKey: key)
                if key == "voiceAutoRead" || key == VoicePreference.quietKey {
                    NotificationCenter.default.post(TrustVoicePreferenceDidChange(affectsPhone: key == VoicePreference.quietKey))
                }
            }
        ).watchingDefaults(key)
    }

    static func liveBool(
        id: String, page: String, label: String, key: String, defaultOn: Bool,
        note: String = "",
        apply: @escaping @MainActor @Sendable (any SettingsHost, Bool, QuietSettingWrite) async throws -> Void
    ) -> QuietSetting {
        QuietSetting(
            id: id, page: page, label: label, kind: .boolean, note: note,
            read: { _ in .bool(try checkedBool(key, defaultOn, label: label)) },
            write: { appModel, value, context in try await apply(appModel, try boolValue(value, label), context) }
        ).watchingDefaults(key)
    }

    static func checkedPreference<Value>(_ key: String, label: String, kind: String, repair: String) throws -> Value? {
        guard let saved = UserDefaults.standard.object(forKey: key) else { return nil }
        guard let value = saved as? Value else {
            throw QuietSettingError.unreadable("\(label)'s saved preference \(key) is not \(kind). \(repair)")
        }
        return value
    }

    public static func checkedBool(_ key: String, _ defaultOn: Bool, label: String) throws -> Bool {
        try checkedPreference(key, label: label, kind: "a Boolean",
            repair: "Choose on or off on its Settings page to repair it; the damaged value is kept aside then.") ?? defaultOn
    }

    static func cognitionLane(
        id: String, page: String = "settings", label: String, key: String, defaultOn: Bool,
        lane: QuietCognitionLane
    ) -> QuietSetting {
        liveBool(
            id: id, page: page, label: label, key: key, defaultOn: defaultOn,
            note: "",
            apply: { appModel, enabled, context in
                await appModel.setCognitionLane(lane, enabled: enabled)
                if enabled, id != ReplyInfluence.voice.key, !NativeCognitionRuntime.innerLifeIsOn(defaults: .standard) {
                    context.detail.record("suspended", .string("Saved; it waits while settings.inner_life is off and resumes as set."))
                }
            }
        ).userRaises()
    }

    @MainActor
    static func saveMemoryPolicy(
        _ appModel: any SettingsHost, _ label: String,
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

    static func posture(
        id: String, label: String, note: String = "",
        read: @escaping @MainActor @Sendable (any SettingsHost) async -> JSONValue
    ) -> QuietSetting {
        QuietSetting(
            id: id, page: "trust", label: label, kind: .text,
            note: note, ownerOnly: true, read: read
        )
    }

    static func postureEdit(
        id: String, label: String, kind: QuietSetting.Kind, choices: [String] = [],
        note: String = "",
        raises: @escaping @MainActor @Sendable (any SettingsHost, JSONValue, JSONValue) -> Bool = { _, current, wanted in
            wanted == .bool(true) && current != .bool(true)
        },
        read: @escaping @MainActor @Sendable (any SettingsHost) async -> JSONValue,
        write: @escaping @MainActor @Sendable (any SettingsHost, JSONValue, QuietSettingWrite) async throws -> Void
    ) -> QuietSetting {
        let users: @MainActor @Sendable (any SettingsHost, JSONValue, Turn) async -> QuietSettingError? = { host, value, turn in
            raises(host, await read(host), value) ? await usersCall("Changing \(label) to \(value.scalarText ?? "that")", trustPlace(id), setting: id,
                value: value, dataRoot: host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn) : nil
        }
        return QuietSetting(
            id: id, page: "trust", label: label, kind: kind, choices: choices,
            note: note, read: read, write: write, check: users
        )
    }


    static func macControlVerb(
        id: String, label: String, field: MacControlPolicyWireSnapshot.CodingKeys,
        get: @escaping @Sendable (MacControlPolicyWireSnapshot) -> Bool
    ) -> QuietSetting {
        postureEdit(
            id: "trust.mac_control_\(id)", label: label, kind: .boolean,
            note: "Part of the Mac control policy. Turning it on turns Mac control on with it; turning it off changes only this switch.",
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
                let raise = await usersCall("Turning \(label) on", trustPlace(setting), setting: setting, value: value,
                                            dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: context.turn)
                try await saveMacControl(appModel, field: field, enabled: enabled, label, context: context, get: get, guardedByLockedPolicy: { locked in
                    let policy = locked["macControlPolicy"]?.objectValue
                    let master = MacControlPolicyWireSnapshot.CodingKeys.enabled.rawValue
                    if enabled, let raise, policy?[master] != .bool(true) || policy?[field.rawValue] != .bool(true) { throw raise }
                })
            }
        ).onTab("mac")
    }

    static func macControlPatch(_ field: MacControlPolicyWireSnapshot.CodingKeys, enabled: Bool) -> [String: Any] {
        var block: [String: Any] = [field.rawValue: enabled]
        if enabled, field != .enabled { block[MacControlPolicyWireSnapshot.CodingKeys.enabled.rawValue] = true }
        return ["macControlPolicy": block]
    }

    @MainActor
    static func saveMacControl(
        _ appModel: any SettingsHost, field: MacControlPolicyWireSnapshot.CodingKeys, enabled: Bool, _ label: String,
        context: QuietSettingWrite, get: @Sendable (MacControlPolicyWireSnapshot) -> Bool,
        guardedByLockedPolicy: (@Sendable ([String: JSONValue]) throws -> Void)?
    ) async throws {
        do {
            let master = MacControlPolicyWireSnapshot.CodingKeys.enabled.rawValue
            var patch = macControlPatch(field, enabled: enabled).mapValues { JSONValue(fromFoundation: $0) }
            if let restore = context.detail.restoring {
                guard let block = restore["macControlPolicy"]?.objectValue, block[field.rawValue] == .bool(enabled),
                      Set(block.keys).isSubset(of: [field.rawValue, master]),
                      field == .enabled || block[master] == nil || block[master] == .bool(false)
                        || context.detail.expecting?["macControlPolicy"]?.objectValue?[master] == .bool(true) else {
                    throw QuietSettingError.unavailable("The saved Mac change cannot be restored.")
                }
                patch = ["macControlPolicy": .object(block)]
            }
            let write = try await TrustCenter(dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot())
                .writeSetting(patch, expecting: context.detail.expecting, guardedByLockedPolicy: guardedByLockedPolicy)
            let saved = write.policy
            guard saved.macControlPolicy != nil else {
                throw QuietSettingError.unavailable(
                    "\(label) saved without a readable Mac control block, so nothing can be "
                    + "claimed about it.")
            }
            let old = write.before["macControlPolicy"]?.objectValue ?? [:]
            let reversible = !old.values.contains(.null) && old[field.rawValue] == .bool(write.previous.macControlPolicy.map(get) ?? false)
            context.detail.record(write, reversible: reversible) {
                .bool($0.macControlPolicy.map(get) ?? false)
            }
            if let effective = TrustAccessModeCapabilityCatalog.effectiveMacControlPolicy(saved) {
                context.detail.record("allowed_by_policy", .bool(effective.enabled && get(effective)))
            }
            appModel.applySavedTrustPolicy(saved, status: "Mac Control policy saved")
        } catch let error as QuietSettingError {
            throw error
        } catch let error as ToolFailureError {
            throw error
        } catch {
            throw QuietSettingError.unavailable(
                "\(label) was not saved: \(error.localizedDescription)")
        }
    }
}
