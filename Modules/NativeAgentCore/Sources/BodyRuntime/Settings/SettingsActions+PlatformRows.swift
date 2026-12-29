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
        appendDiagnosticsAndDeliveryRows(into: &rows)
        appendMemoryRows(into: &rows)
        appendAppearanceRows(into: &rows)
        appendInnerLifeRows(into: &rows)
        appendServiceRows(into: &rows)
    }

    private static func appendDiagnosticsAndDeliveryRows(into rows: inout [QuietSetting]) {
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
            note: "On, I reach you on the phone with my alerts; off, I never use the phone and never send "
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
            note: "I keep unasked news in Inbox when alerts are off or grouped.",
            read: { _ in
                .string(
                    "Phone returns a delivery receipt. For Telegram I record sending. For Mac I record whether the banner posted.")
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
    }

    private static func appendMemoryRows(into rows: inout [QuietSetting]) {
        rows += personalityRows
        rows.append(QuietSetting(
            id: "memories.knowledge_graph", page: "settings", label: "Knowledge graph",
            kind: .boolean, note: "I connect people, places and other things I remember.",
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
            note: "Off stops automatic recall across chats. I still save chats and memories.",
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
    }

    private static func appendAppearanceRows(into rows: inout [QuietSetting]) {
        rows.append(defaultsBool(
            id: "settings.dark_mode", page: "settings",
            label: "Dark appearance", key: "nativeagent.darkMode", defaultOn: true
        ))
        rows.append(defaultsBool(
            id: "settings.window_follows", page: "settings",
            label: "The window follows me", key: WindowFollowsPreference.key, defaultOn: true,
            note: "I show what I'm working on beside our chat until I'm done. Click to keep it open or close it for this reply. "
                + "In a small window or the HUD, I describe it in chat. When this is off, only a page I show you moves the window."
        ))
        rows.append(QuietSetting(
            id: "settings.haze_color", page: "settings",
            label: "Haze colour", kind: .choice,
            choices: HazeColor.allCases.map(\.rawValue),
            note: "The colour of the soft light behind my window.",
            read: { _ in
                guard let saved = UserDefaults.standard.object(forKey: HazeColor.key) else {
                    return .string(HazeColor.defaultValue.rawValue)
                }
                guard let raw = saved as? String, HazeColor(stored: raw) != .unavailable else {
                    throw QuietSettingError.unreadable("I can't use the saved colour. Choose another one.")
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
            note: "Simple keeps chat and my pages together. Advanced adds Diagnostics and the Work pane. "
                + "Agent shows my screen. HUD floats over your desktop.",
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
            label: "Keyboard shortcut to summon me", key: "globalHotkeyEnabled", defaultOn: true,
            apply: { appModel, enabled, context in appModel.setGlobalHotkeyEnabled(enabled) }
        ))
    }

    private static func appendInnerLifeRows(into rows: inout [QuietSetting]) {
        rows.append(liveBool(
            id: "settings.inner_life", page: "settings",
            label: "An inner life", key: "cognitiveSubstrateEnabled", defaultOn: true,
            note: "Off pauses inner activity and keeps my choices.",
            apply: { appModel, enabled, context in
                let (running, problem) = await appModel.setInnerLifeEnabled(enabled)
                if running != enabled {
                    throw QuietSettingError.unavailable(
                        problem ?? "The inner life did not turn \(enabled ? "on" : "off").")
                }
                if let problem { context.detail.record("detail", .string(problem)) }
            }
        ).userRaises())
        ReplyInfluence.migrate(.standard)
        for part in ReplyInfluence.allCases {
            rows.append(cognitionLane(id: part.key, label: part.title, key: part.key, defaultOn: true, lane: .reply(part)))
        }
        rows.append(cognitionLane(
            id: "settings.inner_life_background", label: "Think about news in the background",
            key: "cognitiveSubstrateBackgroundEnabled", defaultOn: true, lane: .background
        ))
        rows.append(cognitionLane(
            id: "settings.reflection", label: "Reflection between conversations",
            key: "cognitiveSubstrateReflectionEnabled", defaultOn: true, lane: .reflection
        ))
        rows.append(QuietSetting(
            id: "settings.daily_reflection_budget", page: "settings",
            label: "Reflections in 24 hours", kind: .number, choices: (0...8).map(String.init),
            note: "Zero also stops dream reflections.",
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
        ).watchingDefaults("cognitiveSubstrateDailyReflectionBudget").userRaises())
        rows.append(cognitionLane(
            id: "settings.organism_kernel", label: "Energy and my body clock",
            key: "organismKernelEnabled", defaultOn: true, lane: .organism
        ))
        rows.append(QuietSetting(
            id: "settings.memory_in_every_reply", page: "settings",
            label: "Memory in every reply", kind: .choice, choices: ["off", "active"],
            note: "Off, I can still recall relevant memories. Turn off Remember across conversations to stop automatic recall.",
            read: { _ in
                guard let saved = UserDefaults.standard.object(forKey: "contextFlowMode") else { return .string("active") }
                guard let raw = saved as? String, ContextFlowMode(rawValue: raw) != nil else {
                    throw QuietSettingError.unreadable("I can’t read this choice. Choose Off or Active to replace it and keep the damaged value aside.")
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
        rows.append(OwnWork.setting)
    }

    private static func appendServiceRows(into rows: inout [QuietSetting]) {
        rows.append(QuietSetting(
            id: "research.search_url", page: "settings", label: "Search service",
            kind: .text,
            note: "Find saves a SearXNG service running on this Mac. Without one, I search in a Chrome tab of my own, or in this Mac’s browser if it has no Chrome.",
            read: { appModel in .string(try await appModel.searchServiceURL) },
            write: { appModel, value, context in
                let raw = try stringValue(value, "Search service").trimmingCharacters(in: .whitespaces)
                if raw.caseInsensitiveCompare("auto") == .orderedSame {
                    do {
                        _ = try await appModel.findSearchService(context: context)
                    } catch {
                        throw QuietSettingError.unavailable(
                            "I couldn't select a search service. \(error.localizedDescription) You can enter the address yourself.")
                    }
                    return
                }
                do {
                    try await appModel.saveSearchServiceURL(raw)
                } catch {
                    throw QuietSettingError.unavailable(
                        "I couldn't save the address. \(error.localizedDescription) Check the address or choose Find on this Mac.")
                }
            }
        ).replacingUnreadableValue())

        rows.append(Unasked.setting)
        rows.append(botScheduleFloor)

        rows.append(imageModel)
    }
}
