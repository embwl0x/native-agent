import ProviderRouting
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import AVFoundation
// Blueprint: | `SettingsActions+Authority.swift` | Decision checks, direction rules and value decoding |

extension SettingsActions {
    struct TrustVoicePreferenceDidChange: NotificationCenter.MainActorMessage {
        typealias Subject = NSObject
        var affectsPhone = true
    }
    public static let fullMacRefusal =
        "Below Full Mac, turning Full Mac on is the user's: it is made when they ask for it in their own turn, or on their card. The agent's "
        + "own preset choices are Safe, Work mode and Builder, and a choice that widens what the agent may do asks the user."

    public static let activityTitleChoices = ["apps", "windows", "browsers"]
    public static let activityRetentionChoices = ["7", "14", "30", "90"]
    public static let macPresetChoices = ["off", "watch", "assistant", "full"]

    public static let ownerOnlyRefusal =
        "Under Full Mac this lever is yours unless an untrusted voice steers the turn. Below Full Mac, it is the user's to decide: "
        + "their own ask makes the change; your own idea asks them on a card."


    public static func personDecided(_ args: [String: JSONValue], turn: Turn) -> Bool {
        PermissionLaw.personDecided(tool: "app", input: ["action": .string("setting.set"), "args": .object(args)], turn: turn)
    }

    public static func personDecided(setting id: String, value: JSONValue, turn: Turn) -> Bool {
        PermissionLaw.personDecided(setting: id, value: value, turn: turn)
    }

    static func trustPlace(_ id: String) -> String { id.hasPrefix("trust.mac_") ? "Trust → This Mac" : "Trust → What I may do" }

    static func raiseLock(setting id: String, label: String, value: JSONValue, dataRoot: URL, turn: Turn,
                          raises: @escaping @Sendable ([String: JSONValue]) throws -> Bool) async -> (@Sendable ([String: JSONValue]) throws -> Void)? {
        guard let refused = await usersCall("Changing \(label) to \(value.scalarText ?? "that")", trustPlace(id), setting: id, value: value,
                                            dataRoot: dataRoot, turn: turn) else { return nil }
        return { locked in if try raises(locked) { throw refused } }
    }


    public static func usersCall(_ change: String, _ whereUserDoesIt: String, setting id: String, value: JSONValue,
                                 dataRoot: URL, turn: Turn) async -> QuietSettingError? {
        if personDecided(setting: id, value: value, turn: turn) { return nil }
        do {
            if try await TrustCenter(dataRoot: dataRoot).agentOwnsLevers(turn: turn) { return nil }
        } catch { return .unavailable(error.localizedDescription) }
        return .users(
            "\(change) is the user's to decide (\(whereUserDoesIt)): this exact change asks "
            + "them on a card, and their Approve makes it.")
    }

    public static func lowerOnly(
        id: String, page: String, label: String, safe: Bool = false, whereUserDoesIt: String,
        note: String = "",
        read: @escaping @MainActor @Sendable (any SettingsHost) async throws -> Bool,
        write: @escaping @MainActor @Sendable (any SettingsHost, Bool, QuietSettingWrite) async throws -> Void
    ) -> QuietSetting {
        let way = safe ? "on" : "off"
        let users: @Sendable (Bool, JSONValue, URL, Turn) async -> QuietSettingError? = { wanted, value, root, turn in
            wanted == safe ? nil : await usersCall("Turning \(label) \(wanted ? "on" : "off")", whereUserDoesIt,
                                                  setting: id, value: value, dataRoot: root, turn: turn)
        }
        return QuietSetting(
            id: id, page: page, label: label, kind: .boolean,
            note: ["You may turn this \(way); turning it \(safe ? "off" : "on") is yours under Full Mac unless an untrusted voice steers "
                + "the turn; below Full Mac your call asks the user.", note]
                .filter { !$0.isEmpty }.joined(separator: " "),
            read: { .bool(try await read($0)) },
            write: { host, value, context in
                let wanted = try boolValue(value, label)
                guard wanted != (try await read(host)) else { return }
                if let refused = await users(wanted, value, host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), context.turn) {
                    throw refused
                }
                try await write(host, wanted, context)
                guard try await read(host) == wanted else {
                    throw QuietSettingError.unavailable(
                        "\(label) did not turn \(wanted ? "on" : "off"): the page's own setter did not take. "
                        + "Check \(AppToolExecutor.doorDoctor), then try again.")
                }
            },
            check: { host, value, turn in
                let wanted: Bool
                do { wanted = try boolValue(value, label) } catch { return error as? QuietSettingError }
                do { guard wanted != (try await read(host)) else { return nil } }
                catch { return .unavailable("\(label) could not be read: \(error.localizedDescription). Repair its settings owner before changing it.") }
                return await users(wanted, value, host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn)
            }
        )
    }

    public static func narrowOnly(
        id: String, page: String, label: String, whereUserDoesIt: String, note: String = "",
        read: @escaping @MainActor @Sendable (any SettingsHost) async throws -> [String],
        write: @escaping @MainActor @Sendable (any SettingsHost, [String], QuietSettingWrite) async throws -> Void
    ) -> QuietSetting {
        let users: @Sendable ([String], Set<String>, JSONValue, URL, Turn) async -> QuietSettingError? = { wanted, current, value, root, turn in
            let added = wanted.filter { !current.contains($0) }
            return added.isEmpty ? nil : await usersCall("Adding \(added.joined(separator: ", ")) to \(label)", whereUserDoesIt,
                                                        setting: id, value: value, dataRoot: root, turn: turn)
        }
        return QuietSetting(
            id: id, page: page, label: label, kind: .list,
            note: ["You may remove entries; adding one is yours under Full Mac unless an untrusted voice steers the turn; "
                + "below Full Mac your call asks the user. Send the whole list you want.", note]
                .filter { !$0.isEmpty }.joined(separator: " "),
            read: { .array(try await read($0).map { .string($0) }) },
            write: { host, value, context in
                let wanted = try listValue(value, label)
                let current = Set(try await read(host))
                if let refused = await users(wanted, current, value, host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), context.turn) {
                    throw refused
                }
                let requested = Set(wanted)
                guard requested != current else { return }
                try await write(host, wanted, context)
                guard Set(try await read(host)) == requested else {
                    throw QuietSettingError.unavailable(
                        "\(label) did not change: the page's own save did not take. Check \(AppToolExecutor.doorDoctor), then try again.")
                }
            },
            check: { host, value, turn in
                let wanted: [String]
                do { wanted = try listValue(value, label) } catch { return error as? QuietSettingError }
                do { return await users(wanted, Set(try await read(host)), value, host.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn) }
                catch { return .unavailable("\(label) could not be read: \(error.localizedDescription). Repair its settings owner before changing it.") }
            }
        )
    }


    public static func boolValue(_ value: JSONValue, _ label: String) throws -> Bool {
        switch value {
        case .bool(let flag): return flag
        case .string(let raw):
            switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "on", "1": return true
            case "false", "no", "off", "0": return false
            default: break
            }
        case .int(let number): return number != 0
        default: break
        }
        throw QuietSettingError.badValue("\(label) takes true or false.")
    }

    static func stringValue(_ value: JSONValue, _ label: String) throws -> String {
        if case .string(let raw) = value { return raw }
        throw QuietSettingError.badValue("\(label) takes a string.")
    }

    static func intValue(_ value: JSONValue, _ label: String) throws -> Int {
        if let parsed = value.exactIntegerValue { return parsed }
        if case .string(let raw) = value,
           let parsed = Int(raw.trimmingCharacters(in: .whitespaces)) { return parsed }
        throw QuietSettingError.badValue("\(label) takes a whole number.")
    }

    static func listValue(_ value: JSONValue, _ label: String) throws -> [String] {
        let raw: [String]
        switch value {
        case .array(let rows):
            raw = try rows.map { row in
                guard case .string(let text) = row else {
                    throw QuietSettingError.badValue("\(label) takes a list of lines.")
                }
                return text
            }
        case .string(let text):
            raw = text.components(separatedBy: .newlines)
        default:
            throw QuietSettingError.badValue("\(label) takes a list of lines.")
        }
        return raw
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func choiceValue(_ value: JSONValue, _ label: String, _ choices: [String]) throws -> String {
        let raw = try stringValue(value, label)
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let match = choices.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw QuietSettingError.badValue(
                "\(label) takes one of: \(choices.joined(separator: ", ")).")
        }
        return match
    }

    @concurrent
    static func readMindPolicy(root: URL) async throws -> TrustPolicy {
        try await TrustCenter(dataRoot: root).getTrust()
    }


    @MainActor
    static func loadedTrustPolicy(_ appModel: any SettingsHost, _ label: String) throws -> TrustPolicy {
        guard let policy = appModel.trustPolicy else {
            throw QuietSettingError.unavailable(
                "The Trust policy is unavailable, so \(label.lowercased()) cannot be read or changed. Read Trust and repair its reported policy error.")
        }
        return policy
    }

    @MainActor
    static func readsWithCloudVoice(_ host: any SettingsHost) throws -> Bool {
        let readsWithCloud = VoiceOutputModeSelection.resolve(for: try loadedTrustPolicy(host, "Read-aloud voice")) == .openAI
        VoicePreference.separateSharedName(readsWithCloud: readsWithCloud)
        return readsWithCloud
    }

    @MainActor
    static func readAloudVoiceValue(_ value: JSONValue, host: any SettingsHost) throws -> String {
        let name = try stringValue(value, "Read-aloud voice")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "" }
        if try readsWithCloudVoice(host) { return name }
        guard let voice = VoicePreference.nativeVoice(identifier: name) else {
            throw QuietSettingError.badValue(
                """
                    The read-aloud voice \"\(name)\" is not installed on this Mac. Use an installed AVSpeechSynthesisVoice identifier, or leave it empty for \
                    the Mac's own voice.
                    """)
        }
        return voice.identifier
    }

    static func presetWidensMac(_ preset: MobileTrustAction.Preset, held: MacControlPolicyWireSnapshot?) -> Bool {
        let planned = TrustAccessModeCapabilityCatalog.macControlPolicy(for: preset.plan.agentAccessMode)
        let switches: [KeyPath<MacControlPolicyWireSnapshot, Bool>] = [\.enabled, \.applesScriptAllowed, \.jxaAllowed, \.shortcutsAllowed,
            \.accessibilityAllowed, \.systemControlAllowed, \.fileOpsAllowed, \.shellAllowed, \.notificationsAllowed, \.spotlightAllowed]
        return switches.contains { planned[keyPath: $0] && held?[keyPath: $0] != true }
    }

}
