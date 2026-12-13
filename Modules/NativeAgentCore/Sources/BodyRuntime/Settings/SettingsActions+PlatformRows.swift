import MindCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
// Blueprint: | `SettingsActions+PlatformRows.swift` | Platform, cognition and research settings |

extension SettingsActions {
    private static func autoDoctorSetting(_ key: String, label: String, kind: QuietSetting.Kind, note: String,
                                         read: @escaping @Sendable (AutoDoctorConfig) -> JSONValue) -> QuietSetting {
        QuietSetting(id: "auto_doctor." + key, page: "diagnostics", label: label, kind: kind, note: note,
            read: { host in
                let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                return read(try DoctorReadout.readCheckedAutoDoctorConfig(dataRoot: root))
            },
            write: { host, value, context in
                let saved: JSONValue
                if kind == .number {
                    let seconds = try intValue(value, label)
                    guard seconds >= AutoDoctorConfig.minimumIntervalSeconds else {
                        throw QuietSettingError.badValue("Use at least \(AutoDoctorConfig.minimumIntervalSeconds) seconds.")
                    }
                    saved = .int(Int64(seconds))
                } else {
                    saved = .bool(try boolValue(value, label))
                }
                let root = host.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                try DoctorReadout.writeAutoDoctorValue(saved, key: key, dataRoot: root)
                guard root.standardizedFileURL == PersistenceCore.defaultDataRoot().standardizedFileURL else { return }
                let outcome = await NativeAgentEngine.restartBackgroundLoop(id: "doctor_auto_run")
                if let message = outcome.surfaceMessage { context.detail.record("doctor_reload", .string(message)) }
            }
        ).replacingUnreadableValue()
    }

    static func appendPlatformRows(into rows: inout [QuietSetting]) {
        rows += [
            autoDoctorSetting("enabled", label: "Automatic Doctor checks", kind: .boolean,
                note: "Run automatic diagnostics on the Doctor schedule.",
                read: { .bool($0.enabled ?? true) }),
            autoDoctorSetting("run_on_startup", label: "Run Doctor at startup", kind: .boolean,
                note: "Run a check when NativeAgent starts if automatic Doctor checks are enabled.",
                read: { .bool($0.runOnStartup ?? true) }),
            autoDoctorSetting("interval_seconds", label: "Automatic Doctor interval", kind: .number,
                note: "Seconds between automatic checks. The minimum is \(AutoDoctorConfig.minimumIntervalSeconds).",
                read: { .int(Int64($0.intervalSeconds ?? AutoDoctorConfig.defaultIntervalSeconds)) }),
        ]
        rows.append(defaultsBool(
            id: "notifications.channel_push", page: "settings",
            label: "Deliver to the phone", key: NotificationChannelPreference.pushKey,
            defaultOn: true,
            note: "On, I reach you on the phone with the morning brief and my alerts; off, I never use the phone and never send "
                + "those somewhere louder instead."
        ))
        rows.append(defaultsBool(
            id: "notifications.channel_telegram", page: "settings",
            label: "Deliver to Telegram", key: NotificationChannelPreference.telegramKey,
            defaultOn: true,
            note: "On, I reach you on Telegram when it is where you last talked to me; off, I never reach you there."
        ))
        rows.append(defaultsBool(
            id: "notifications.channel_in_app", page: "settings",
            label: "Deliver as a Mac notification", key: NotificationChannelPreference.inAppKey,
            defaultOn: true,
            note: "On, I post a banner on this Mac; the Inbox card and Activity row are records of what happened, so I write them either way."
        ))
        rows.append(QuietSetting(
            id: "notifications.delivery_receipts", page: "settings",
            label: "Delivery receipts recorded", kind: .text,
            note: "Not a switch but what proves I reached you, per channel: only the phone returns a delivery receipt, for Telegram "
                + "I keep only my own record of sending, the Mac banner records only whether it posted, and an Inbox card exists only "
                + "when a trigger or scheduled job wrote one first (a direct tap on your shoulder writes none).",
            read: { _ in
                .string(
                    "phone=paired-device receipt; "
                    + "telegram=router ledger entry, no device receipt, inbox card only when "
                    + "the caller wrote one; "
                    + "mac=banner posted or not, no device receipt")
            }
        ))

        for (id, label, field, keyPath) in [
            ("image_understanding", "Image understanding", "vision_api_calls", \TrustMultimodalPolicy.vision_api_calls),
            ("pdf_reading", "Read PDFs", "file_ingestion_pdf", \TrustMultimodalPolicy.file_ingestion_pdf),
        ] as [(String, String, String, KeyPath<TrustMultimodalPolicy, Bool> & Sendable)] {
            rows.append(QuietSetting(
                id: "settings.\(id)", page: "settings", label: label, kind: .boolean,
                note: "",
                read: .multimodal(keyPath),
                write: { host, value, _ in
                    let enabled = try boolValue(value, label)
                    let saved = try await TrustPolicyToolWriter.applyTrustPolicyPatch(
                        body: ["multimodalPolicy": [field: enabled]],
                        dataRoot: host.dataRootOverride ?? PersistenceCore.defaultDataRoot())
                    host.applySavedTrustPolicy(saved, status: "\(label) saved")
                    guard saved.multimodalPolicy?[keyPath: keyPath] == enabled else {
                        throw QuietSettingError.unavailable("\(label) was not saved: its stored value did not change.")
                    }
                }
            ).ownedByMind())
        }
        rows += personalityRows
        rows.append(QuietSetting(
            id: "memories.knowledge_graph", page: "settings", label: "Knowledge graph",
            kind: .boolean,
            read: .memory(\TrustMemoryPolicy.knowledge_graph_enabled),
            write: { appModel, value, context in
                let enabled = try boolValue(value, "Knowledge graph")
                try await saveMemoryPolicy(appModel, "Knowledge graph", field: "knowledge_graph_enabled",
                    enabled: enabled, expecting: \.knowledge_graph_enabled)
            }
        ).ownedByMind())
        rows.append(QuietSetting(
            id: "memories.cross_session", page: "settings", label: "Remember across conversations",
            kind: .boolean,
            note: "On, I bring in what is relevant from every past conversation, not just this one.",
            read: .memory(\TrustMemoryPolicy.cross_session_recall),
            write: { appModel, value, context in
                let enabled = try boolValue(value, "Remember across conversations")
                try await saveMemoryPolicy(
                    appModel, "Remember across conversations", field: "cross_session_recall", enabled: enabled,
                    expecting: \.cross_session_recall)
            }
        ).ownedByMind())
        rows.append(QuietSetting(
            id: "memories.recur_to_facts", page: "settings", label: "Recurring memories are proposed as facts",
            kind: .boolean,
            note: "On, what keeps coming back in my memories is proposed as a lasting fact to accept.",
            read: .memory(\TrustMemoryPolicy.adaptive_promotion),
            write: { appModel, value, context in
                let enabled = try boolValue(value, "Recurring memories are proposed as facts")
                try await saveMemoryPolicy(appModel, "Recurring memories are proposed as facts", field: "adaptive_promotion",
                    enabled: enabled, expecting: \.adaptive_promotion)
            }
        ).ownedByMind())
        rows.append(personalityName)
        rows.append(personalityUserName)

        rows.append(defaultsBool(
            id: "settings.dark_mode", page: "settings",
            label: "Dark appearance", key: "nativeagent.darkMode", defaultOn: true
        ))
        rows.append(defaultsBool(
            id: "settings.window_follows", page: "settings",
            label: "The window follows me", key: WindowFollowsPreference.key, defaultOn: true,
            note: "On, the window shows what I am working on while I work: the Desk item I change, my memories while I recall. "
                + "It never comes to the front, and once you pick a page or type, it stays where you put it until I finish. "
                + "Off, the window moves only when I show you a page."
        ))
        rows.append(QuietSetting(
            id: "settings.haze_color", page: "settings",
            label: "Haze colour", kind: .choice,
            choices: HazeColor.allCases.map(\.rawValue),
            note: "The colour of the soft light drifting behind my window, from these presets only.",
            read: { _ in
                guard let saved = UserDefaults.standard.object(forKey: HazeColor.key) else {
                    return .string(HazeColor.defaultValue.rawValue)
                }
                guard let raw = saved as? String, HazeColor(stored: raw) != .unavailable else {
                    throw QuietSettingError.unreadable("Unsupported saved haze color. Choose a color in Settings to repair it.")
                }
                return .string(raw)
            },
            write: { _, value, context in
                UserDefaults.standard.set(try choiceValue(value, "Haze colour", HazeColor.allCases.map(\.rawValue)), forKey: HazeColor.key)
            }
        ).watchingDefaults(HazeColor.key))
        rows.append(QuietSetting(
            id: "settings.view_mode", page: "settings",
            label: "View", kind: .choice, choices: SimpleViewMode.choices,
            note: "simple shows me, my places (Chat, Desk, mine and Control, where Settings is a tab) and my folded agents and helpers "
                + "beside one chat; advanced adds Diagnostics and the Work pane; agent shows a window onto my own screen.",
            read: { _ in .string(try SimpleViewMode.checkedCurrent()) },
            write: { _, value, context in UserDefaults.standard.set(try choiceValue(value, "View", SimpleViewMode.choices), forKey: SimpleViewMode.key) }
        ).watchingDefaults(SimpleViewMode.key))
        rows.append(defaultsBool(
            id: "settings.sidebar_hidden", page: "settings",
            label: "Hide sidebar", key: WorkPaneSnapshot.Preferences.sidebarsHiddenKey,
            note: "On hides the main window's sidebar. Off shows it again."
        ).ownedByMind())
        rows.append(liveBool(
            id: "settings.global_hotkey", page: "settings",
            label: "Global hotkey", key: "globalHotkeyEnabled", defaultOn: true,
            apply: { appModel, enabled, context in appModel.setGlobalHotkeyEnabled(enabled) }
        ))
        rows.append(liveBool(
            id: "settings.inner_life", page: "settings",
            label: "An inner life", key: "cognitiveSubstrateEnabled", defaultOn: true,
            note: "The master over my inner life: off suspends every part of it, each kept as set; on resumes them as set.",
            apply: { appModel, enabled, context in
                let (running, problem) = await appModel.setInnerLifeEnabled(enabled)
                if running != enabled {
                    throw QuietSettingError.unavailable(
                        problem ?? "The inner life did not turn \(enabled ? "on" : "off").")
                }
                if let problem { context.detail.record("detail", .string(problem)) }
            }
        ).ownedByMind())
        rows.append(cognitionLane(
            id: "settings.inner_life_capsule", label: "Give me a thought summary",
            key: "cognitiveSubstrateCapsuleEnabled", defaultOn: true, lane: .capsule
        ))
        rows.append(cognitionLane(
            id: "settings.inner_life_background", label: "Keep thinking in the background",
            key: "cognitiveSubstrateBackgroundEnabled", defaultOn: true, lane: .background
        ))
        rows.append(cognitionLane(
            id: "settings.reflection", label: "Reflection between conversations",
            key: "cognitiveSubstrateReflectionEnabled", defaultOn: true, lane: .reflection
        ))
        rows.append(QuietSetting(
            id: "settings.daily_reflection_budget", page: "settings",
            label: "Reflections in 24 hours", kind: .number, choices: (0...8).map(String.init),
            note: "How many times I may reflect in any 24 hours, 0 to 8, the same number as Cognition's stepper.",
            read: { _ in
                let budget: Int? = try checkedPreference("cognitiveSubstrateDailyReflectionBudget", label: "Reflections in 24 hours",
                    kind: "a whole number", repair: "Choose 0 to 8 on its Settings page to repair it; the damaged value is kept aside then.")
                return .int(Int64(budget ?? 2))
            },
            write: { appModel, value, context in
                await appModel.setReflectionBudget(try intValue(value, "Reflections in 24 hours"))
            },
            check: { _, value, _ in
                guard let budget = try? intValue(value, "Reflections in 24 hours"), (0...8).contains(budget) else {
                    return QuietSettingError.badValue("Reflections in 24 hours takes 0 to 8.")
                }
                return nil
            }
        ).watchingDefaults("cognitiveSubstrateDailyReflectionBudget").ownedByMind())
        rows.append(cognitionLane(
            id: "settings.organism_kernel", label: "Moods, energy, and a clock of my own",
            key: "organismKernelEnabled", defaultOn: true, lane: .organism
        ))
        rows.append(QuietSetting(
            id: "settings.memory_in_every_reply", page: "settings",
            label: "Memory in every reply", kind: .choice, choices: ["off", "active"],
            note: "active brings what I remember into every reply from the next one on; setup or safety can hold it off, and the "
                + "change says so when it does.",
            read: { _ in
                guard let saved = UserDefaults.standard.object(forKey: "contextFlowMode") else { return .string("active") }
                guard let raw = saved as? String, ContextFlowMode(rawValue: raw) != nil else {
                    throw QuietSettingError.unreadable("Invalid saved contextFlowMode. Choose Off or Active in Settings to repair it; the damaged value is kept aside then.")
                }
                return .string(raw)
            },
            write: { appModel, value, context in
                let raw = try choiceValue(value, "Memory in every reply", ["off", "active"])
                guard let mode = ContextFlowMode(rawValue: raw) else { return }
                let effective = try await appModel.setContextFlowMode(mode)
                if effective != mode {
                    context.detail.record("effective_now", .string(effective.rawValue))
                    context.detail.record("held_off", .string(
                        "Saved as \(raw), but it is \(effective.rawValue) right now: setup, safety or an "
                        + "environment override holds it there."))
                }
            }
        ).watchingDefaults("contextFlowMode").ownedByMind())
        rows.append(liveBool(
            id: "settings.wander_hour", page: "settings",
            label: "My hour", key: StudioWanderLane.enabledDefaultsKey, defaultOn: StudioWanderLane.enabledByDefault,
            note: "When you step away, I can take an hour of my own with no task set; it runs only while my inner life is on.",
            apply: { _, enabled, context in
                UserDefaults.standard.set(enabled, forKey: StudioWanderLane.enabledDefaultsKey)
                if !NativeCognitionRuntime.innerLifeIsOn(defaults: .standard) {
                    context.detail.record("suspended", .string("Saved; it waits while settings.inner_life is off and resumes as set."))
                }
            }
        ).ownedByMind())

        rows.append(QuietSetting(
            id: "research.search_url", page: "settings", label: "Search service",
            kind: .text,
            note: "The SearXNG address I search through, as http://host:port; auto finds one running on this Mac and saves it.",
            read: { appModel in .string(try await appModel.searchServiceURL) },
            write: { appModel, value, context in
                let raw = try stringValue(value, "Search service").trimmingCharacters(in: .whitespaces)
                if raw.caseInsensitiveCompare("auto") == .orderedSame {
                    do {
                        _ = try await appModel.findSearchService(context: context)
                    } catch {
                        throw QuietSettingError.unavailable(
                            "Search service was not selected: \(error.localizedDescription). Check "
                            + "the reported service or Docker failure, or pass the service's explicit address.")
                    }
                    return
                }
                do {
                    try await appModel.saveSearchServiceURL(raw)
                } catch {
                    throw QuietSettingError.unavailable(
                        "The search service was not saved: \(error.localizedDescription). Pass an address "
                        + "like http://localhost:8888, or auto.")
                }
            }
        ).replacingUnreadableValue())

        let notificationsMaster = "notifications.raise_unasked"
        rows.append(QuietSetting(
            id: notificationsMaster, page: "notifications",
            label: "Raise things unasked", kind: .boolean,
            note: "The master over unsolicited notifications. You may turn it off; turning it on is yours under Full Mac unless an untrusted "
                + "voice steers the turn; below Full Mac your call asks the user.",
            read: { appModel in (await notificationsMasterOn(appModel)).map { .bool($0) } ?? .null },
            write: { appModel, value, context in
                let on = try boolValue(value, "Raise things unasked")
                let root = appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot()
                let turn = context.turn
                if on, await notificationsMasterOn(appModel) != true,
                   let refused = await usersCall("Turning Raise things unasked on", "Settings → Notifications",
                       setting: notificationsMaster, value: value, dataRoot: root, turn: turn) {
                    throw refused
                }
                let refused = ToolFailureError("Raise things unasked is off and the current turn cannot turn it on. Read Settings → Notifications again.",
                    effects: .none, code: "notification_enable_refused", status: .refused)
                let saved: TrustPolicy
                do {
                    saved = try await TrustPolicyToolWriter.applyTrustPolicyPatch(
                        body: ["inboxPolicy": ["enabled": on]],
                        dataRoot: root, guardedByLockedPolicy: { policy in
                            guard on, !TrustCenter.inboxEnabled(in: policy),
                                  !personDecided(setting: notificationsMaster, value: value, turn: turn),
                                  !PermissionLaw.agentOwnsLevers(posture: PermissionLaw.posture(policy), turn: turn) else { return }
                            throw refused
                        }
                    )
                } catch let failure as ToolFailureError where failure.code == refused.code {
                    throw failure
                } catch {
                    throw QuietSettingError.unavailable(
                        "Raise things unasked was not turned \(on ? "on" : "off"): \(error.localizedDescription). "
                        + "Try again in a moment.")
                }
                appModel.applySavedTrustPolicy(saved, status: "Notification policy saved")
            },
            check: { appModel, value, turn in
                guard (try? boolValue(value, "Raise things unasked")) == true, await notificationsMasterOn(appModel) != true else { return nil }
                return await usersCall("Turning Raise things unasked on", "Settings → Notifications", setting: notificationsMaster,
                    value: value, dataRoot: appModel.dataRootOverride ?? PersistenceCore.defaultDataRoot(), turn: turn)
            }
        ))
        rows.append(botScheduleFloor)

        rows.append(imageModel)
    }
}
