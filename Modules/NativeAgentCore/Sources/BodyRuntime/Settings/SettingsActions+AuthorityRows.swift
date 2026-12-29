import ProviderRouting
import Foundation
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import AVFoundation
// Blueprint: | `SettingsActions+AuthorityRows.swift` | Trust, posture and Mac control settings |

extension SettingsActions {
    static func appendAuthorityRows(into rows: inout [QuietSetting]) {
        appendChatRows(into: &rows)
        rows += providerRows
        appendPostureRows(into: &rows)
        appendMacControlRows(into: &rows)
        appendFeatureRows(into: &rows)
    }

    private static func presetForPolicy(_ policy: TrustPolicy) -> MobileTrustAction.Preset? {
        MobileTrustAction.Preset.matching(policy: policy, accessMode: TrustAccessModeCapabilityCatalog.agentAccessMode(from: policy))
    }

    private static func appendChatRows(into rows: inout [QuietSetting]) {
        rows.append(defaultsBool(
            id: "chat.mood_tint", page: "chat", label: "Warmth in the glass",
            key: MoodTintPreference.key, defaultOn: true,
            note: "The glass takes a breath of warmth from how the agent is "
                + "feeling, damped over hours. Dark mode only; light mode never takes it. "
                + "Off leaves dark mode exactly as it is."
        ))
        rows.append(defaultsBool(
            id: "chat.shotgun", page: "chat", label: "Shotgun",
            key: ShotgunPreference.enabledKey, defaultOn: true,
            note: "On: when the agent starts driving the Mac from this chat, the main window "
                + "steps aside into Shotgun, a small floating chat the user keeps typing in while "
                + "the agent drives. Off: the agent works in the background and the window stays put. "
                + "The agent's to set (10-17: asked to go back in Shotgun, the agent had no switch to reach)."
        ))
        rows += chatModelRows
        rows.append(QuietSetting(
            id: "chat.file_access", page: "chat", label: "Chat file access",
            kind: .choice, choices: ["auto", "workspace", "read_only", "none"],
            ownerOnly: true,
            read: { appModel in .string(appModel.chatFileAccess) }
        ))
        rows.append(defaultsBool(
            id: "chat.read_replies_aloud", page: "chat",
            label: "Read replies aloud", key: "voiceAutoRead",
            note: "Speaks new replies through the speakers."
        ).shown(on: "trust"))
        rows.append(defaultsBool(
            id: "chat.quiet_mode", page: "chat",
            label: "Quiet mode (no audio out)", key: VoicePreference.quietKey,
            note: "On, I stop speaking on the Mac and, once synced, on the phone too. You can still dictate."
        ))
        rows.append(QuietSetting(
            id: "chat.voice_name", page: "chat", label: "Read-aloud voice",
            kind: .text,
            note: "The voice of the read-aloud route in use; each route keeps its own choice. "
                + "Empty means the Mac's chosen system voice locally and \(VoicePreference.cloudDefaultName) "
                + "on the cloud route. Locally this takes an installed AVSpeechSynthesisVoice identifier; "
                + "display names and language codes are not accepted. A sentence in a language that voice does not speak "
                + "is read by the best voice this Mac has for it. On the cloud route it is the route's own voice name. "
                + "The iPhone speaks with the Mac's own voice, whichever route the Mac reads with.",
            read: { host in
                .string(try readsWithCloudVoice(host) ? VoicePreference.cloudName() : VoicePreference.nativeName() ?? "")
            },
            write: { host, value, context in
                let name = try readAloudVoiceValue(value, host: host)
                if try readsWithCloudVoice(host) { VoicePreference.setCloudName(name) } else {
                    VoicePreference.setNativeName(name)
                    NotificationCenter.default.post(TrustVoicePreferenceDidChange())
                }
            },
            check: { host, value, turn in
                do {
                    _ = try readAloudVoiceValue(value, host: host)
                    return nil
                } catch let error as QuietSettingError {
                    return error
                } catch {
                    return .unavailable(error.localizedDescription)
                }
            }
        ))
    }

    private static func appendPostureRows(into rows: inout [QuietSetting]) {
        rows.append(posture(
            id: "trust.permission_level", label: "Permission level",
            note: "Read only. Change trust.preset.",
            read: { appModel in .string(appModel.trustPolicy?.permissionLevel ?? "") }
        ))
        rows.append(posture(
            id: "trust.agent_access_mode", label: "Agent access",
            read: { appModel in
                guard let policy = appModel.trustPolicy else { return .string("") }
                return .string(TrustAccessModeCapabilityCatalog.agentAccessMode(from: policy))
            }
        ))
        let presetRank: @Sendable (JSONValue) -> Int? = { value in
            value.stringValue.flatMap { raw in MobileTrustAction.Preset.allCases.firstIndex { $0.rawValue == raw } }
        }
        rows.append(postureEdit(
            id: "trust.preset", label: "Trust preset", kind: .choice,
            choices: MobileTrustAction.Preset.allCases.map(\.rawValue),
            note: "Safe, Work mode, Builder and full_mac (Full Mac), applied through the page's own preset action. A choice that "
                + "widens what you may do is yours under Full Mac unless an untrusted voice steers the turn; below Full Mac, "
                + "including a raise to Full Mac, it is made on the user's own ask or asks them on a card.",
            raises: { host, current, wanted in
                guard let preset = MobileTrustAction.Preset(rawValue: wanted.stringValue ?? "") else { return true }
                return (presetRank(wanted) ?? Int.max) > (presetRank(current) ?? -1)
                    || presetWidensMac(preset, held: host.trustPolicy?.macControlPolicy)
            },
            read: { appModel in
                guard let policy = appModel.trustPolicy else { return .string("") }
                return .string(presetForPolicy(policy)?.rawValue ?? "")
            },
            write: { appModel, value, context in
                let root = appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                let owns = try await TrustCenter(dataRoot: root).agentOwnsLevers(turn: context.turn)
                let unrestricted = personDecided(setting: "trust.preset", value: value, turn: context.turn) || owns
                let presets = unrestricted ? MobileTrustAction.Preset.allCases : MobileTrustAction.Preset.quietWritable
                let choices = presets.map(\.rawValue)
                let wanted = try choiceValue(value, "Trust preset", choices)
                guard let preset = presets.first(where: { $0.rawValue == wanted }) else {
                    throw QuietSettingError.badValue("Trust preset takes one of: \(choices.joined(separator: ", ")).")
                }
                let lock = unrestricted ? nil : await raiseLock(setting: "trust.preset", label: "Trust preset", value: value,
                    dataRoot: root, turn: context.turn) { locked in
                    let policy = try TrustPolicy(policyObject: locked)
                    let current = presetForPolicy(policy)
                    return (presetRank(value) ?? Int.max) > (current.flatMap { presetRank(.string($0.rawValue)) } ?? -1)
                        || presetWidensMac(preset, held: policy.macControlPolicy)
                }
                if let restore = context.detail.restoring,
                   restore != preset.policyPatch || context.detail.expectedAccess != appModel.chatFileAccess {
                    throw QuietSettingError.unavailable("The preset no longer restores that policy.")
                }
                let saved = try await preset.save(dataRoot: root, fullMacConfirmed: unrestricted,
                    expecting: context.detail.expecting, guardedByLockedPolicy: lock)
                let previous = presetForPolicy(saved.previous)
                let oldAccess = appModel.chatFileAccess
                let access = preset.plan.agentAccessMode
                context.detail.record(saved, reversible: previous?.policyPatch == saved.before && previous?.plan.agentAccessMode == oldAccess,
                    access: (oldAccess, access)) {
                    .string(presetForPolicy($0)?.rawValue ?? "")
                }
                appModel.chatFileAccess = access
                appModel.applySavedTrustPolicy(saved.policy, status: "Trust preset saved: \(preset.title)")
                if preset.plan.refreshAllAfterApply && (saved.before != saved.after || oldAccess != access) {
                    await appModel.refreshAfterTrustChange()
                }
            }
        ))
        rows.append(policySwitch(id: "trust.unattended_work", label: "Let the agent work unattended",
            field: "enableAutonomy", status: "Unattended work saved", read: { $0.enableAutonomy }).onTab("features"))
        rows.append(policySwitch(id: "trust.developer_mode", label: "Developer mode", field: "developerMode",
            status: "Developer mode saved",
            note: "Carries the destructive-action, shell and system-control gates with it, which is what the Trust page's own save does.",
            read: { $0.developerMode }))
    }

    private static func policySwitch(id: String, label: String, field: String, status: String, note: String = "",
                                     read: @escaping @Sendable (TrustPolicy) -> Bool) -> QuietSetting {
        postureEdit(id: id, label: label, kind: .boolean, note: note,
            read: { .bool($0.trustPolicy.map(read) ?? false) },
            write: { host, value, context in
                let enabled = try boolValue(value, label)
                let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                let guardRaise = await raiseLock(setting: id, label: label, value: value, dataRoot: root, turn: context.turn) {
                    enabled && $0[field] != .bool(true)
                }
                let write = try await TrustCenter(dataRoot: root).writeSetting([field: .bool(enabled)],
                    expecting: context.detail.expecting, guardedByLockedPolicy: guardRaise)
                guard read(write.policy) == enabled else {
                    throw QuietSettingError.unavailable("\(label) was not saved: the written policy reads back unchanged.")
                }
                context.detail.record(write, reversible: write.before[field] == .bool(read(write.previous))) { .bool(read($0)) }
                host.applySavedTrustPolicy(write.policy, status: status)
            })
    }

    private static func appendMacControlRows(into rows: inout [QuietSetting]) {
        rows.append(postureEdit(
            id: "trust.mac_control", label: "Mac control", kind: .boolean,
            note: "The master switch over the Mac control policy. Off, none of the per-verb "
                + "allows below apply.",
            read: { appModel in .bool(appModel.trustPolicy?.macControlPolicy?.enabled ?? false) },
            write: { appModel, value, context in
                let enabled = try boolValue(value, "Mac control")
                try await saveMacControl(appModel, field: .enabled, enabled: enabled, "Mac control", context: context, get: { $0.enabled },
                    guardedByLockedPolicy: await raiseLock(setting: "trust.mac_control", label: "Mac control", value: value,
                        dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: context.turn) {
                        locked in enabled
                            && locked["macControlPolicy"]?.objectValue?[MacControlPolicyWireSnapshot.CodingKeys.enabled.rawValue] != .bool(true)
                    })
            }
        ).onTab("mac"))
        rows.append(macControlVerb(
            id: "applescript", label: "Mac control: AppleScript", field: .applesScriptAllowed,
            get: { $0.applesScriptAllowed }))
        rows.append(macControlVerb(
            id: "jxa", label: "Mac control: JXA", field: .jxaAllowed,
            get: { $0.jxaAllowed }))
        rows.append(macControlVerb(
            id: "accessibility", label: "Mac control: Accessibility", field: .accessibilityAllowed,
            get: { $0.accessibilityAllowed }))
        rows.append(macControlVerb(
            id: "file_ops", label: "Mac control: File operations", field: .fileOpsAllowed,
            get: { $0.fileOpsAllowed }))
        rows.append(macControlVerb(
            id: "shell", label: "Mac control: Shell", field: .shellAllowed,
            get: { $0.shellAllowed }))
        rows.append(macControlVerb(
            id: "notifications", label: "Mac control: Notifications", field: .notificationsAllowed,
            get: { $0.notificationsAllowed }))
        rows.append(macControlVerb(
            id: "spotlight", label: "Mac control: Spotlight", field: .spotlightAllowed,
            get: { $0.spotlightAllowed }))
        rows.append(macControlVerb(
            id: "remote_from_iphone", label: "Mac control: Remote from iPhone", field: .remoteFromIosAllowed,
            get: { $0.remoteFromIosAllowed }))
        rows.append(posture(
            id: "trust.outside_workspace_files", label: "Files outside the workspace",
            read: { appModel in .string(appModel.trustPolicy?.filePolicy?.outsideWorkspaceDefault ?? "") }
        ))
    }

    private static func appendFeatureRows(into rows: inout [QuietSetting]) {
        for (id, label, field, keyPath, note) in [
            ("cloud_voice", "Use the cloud voice for reading aloud", "tts_openai", \TrustMultimodalPolicy.tts_openai,
             "Off uses the Mac voice. On needs OpenAI API for Chat and its own key."),
            ("screen_capture", "Allow screen capture", "screen_capture", \TrustMultimodalPolicy.screen_capture, ""),
            ("image_generation", "Allow image generation", "image_generation_openai", \TrustMultimodalPolicy.image_generation_openai, ""),
        ] as [(String, String, String, KeyPath<TrustMultimodalPolicy, Bool> & Sendable, String)] {
            rows.append(lowerOnly(
                id: "trust.\(id)", page: "trust", label: label,
                whereUserDoesIt: "Trust → In chat → \(label)", note: note,
                read: { host in
                    guard let policy = host.trustPolicy?.multimodalPolicy else {
                        throw QuietSettingError.unavailable(
                            "The Trust features policy is unavailable. Open Trust and repair its policy before changing this setting.")
                    }
                    return policy[keyPath: keyPath]
                },
                write: { appModel, enabled, context in
                    guard appModel.trustPolicy?.multimodalPolicy != nil else {
                        throw QuietSettingError.unavailable(
                            "The Trust policy has not loaded yet, so this setting cannot be changed. Try again in a moment.")
                    }
                    let raise = await usersCall("Turning \(label) on", "Trust → In chat → \(label)", setting: "trust.\(id)", value: .bool(enabled),
                                                dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: context.turn)
                    let saved = try await appModel.saveMultimodalPolicy(
                        field: field, enabled: enabled,
                        guardedByLockedPolicy: { locked in
                            let current: JSONValue? = if case .object(let block)? = locked["multimodalPolicy"] {
                                block[field]
                            } else { nil }
                            if enabled, current != .bool(true), let raise { throw raise }
                        })
                    appModel.applySavedTrustPolicy(saved, status: "Multimodal policy saved")
                }
            ).onTab("features"))
        }
    }
}
