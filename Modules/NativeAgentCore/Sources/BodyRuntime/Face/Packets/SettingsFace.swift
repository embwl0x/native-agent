import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `SettingsFace.swift` | Settings read by its parts: how it looks, where I reach the user, what I carry across chats, my inner life, reading, shortcuts and this app; a changed preference (`settingsChanged`) renews only the part that shows it; every control calls its setting's owner |

@MainActor
public protocol SettingsFaceHost: SettingsHost {
    var settingsKeys: (summon: String, refused: [String: String]) { get }
    func settingsAppRows() -> (update: PartFace.Row, about: [PartFace.Row])
}

func settingSetCall(_ id: String, _ value: PartFace.Value? = nil) -> PartFace.Call {
    PartFace.Call("setting.set", value.map { ["setting": .string(id), "value": $0] } ?? ["setting": .string(id)])
}

extension NativeAgentEngine {
    private static let look = ["settings.dark_mode", "settings.haze_color", "settings.view_mode", "settings.sidebar_hidden",
                               "settings.window_follows"]
    private static let reach = [Unasked.id, "notifications.channel_push", "notifications.channel_telegram", "notifications.channel_in_app"]
    private static let carried = ["memories.cross_session", "settings.memory_in_every_reply", meaning, "memories.recur_to_facts",
                                  "memories.knowledge_graph"]
    private static let innerParts = ["settings.inner_life_background", "settings.reflection", "settings.daily_reflection_budget",
                                     "settings.organism_kernel",
                                     "personality.dreams", "personality.rem_cycle", "personality.self_improvement"]
    private static let influences = ReplyInfluence.allCases.map(\.key)
    private static let reading = ["settings.image_understanding", "settings.pdf_reading", searchService]
    private static let shortcuts = ["settings.global_hotkey", shotgun, "settings.what_is_this_shortcut"]
    private static let meaning = "memories.meaning_based"
    private static let innerLife = "settings.inner_life"
    private static let searchService = "research.search_url"
    private static let shotgun = "settings.shotgun_shortcut"
    private static let parts = ["look": look, "reach": reach, "carried": carried, "inner": [innerLife, OwnWork.id] + innerParts + influences, "reading": reading,
                                "shortcuts": shortcuts]
    private static let placed = Set(parts.values.joined())
    private static let owners = ["settings.daily_reflection_budget": "page:cognition", "memories.recur_to_facts": "page:memory_proposals"]

    @MainActor func watchSettings() async {
        let policy = TrustCenter.policyURL(dataRoot: dataRoot)
        await watch(page: "settings", title: "Settings", parts: [
            .init("look", "Appearance", in: "look", "How I look") { try await self.settingsLook() },
            .init("reach", "Notifications", in: "reach", "Where I reach you", paths: [policy]) {
                try await self.settingsReach()
            },
            .init("carried", "Memory", in: "carried", "What I carry across chats",
                  paths: [policy, dataRoot.appendingPathComponent("config/embeddings.json")]) {
                try await self.settingsCarried()
            },
            .init("inner", "Inner life", in: "inner", "My inner life", also: [.init(id: "inner_parts", title: "What runs in it", style: .list, rows: []),
                .init(id: "influences", title: "What shapes my replies", style: .list, rows: [])],
                  paths: [policy], renew: { [cognitionView] in await cognitionView.refreshVitals() }) { try await self.settingsInnerLife() },
            .init("reading", "Reading and search", in: "reading", "Reading and search",
                  paths: [policy, dataRoot.appendingPathComponent("research/config.json")]) {
                [.init(id: "reading", rows: try await self.settingRows(Self.reading, part: "reading"))]
            },
            .init("shortcuts", "Shortcuts", in: "shortcuts", "Shortcuts") { try await self.settingsShortcuts() },
            .init("app", "This app", in: "app", "This app") { try await self.settingsApp() },
        ])
        Task { @MainActor [memory, pages] in
            let changes = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            defer { changes.continuation.finish() }
            var iterator = changes.stream.makeAsyncIterator()
            var previous: [String?]?
            while !Task.isCancelled {
                let snapshot = await memory.readEmbeddingSnapshot(onChange: { changes.continuation.yield(()) })
                let current = [snapshot?.effectiveBackend, snapshot?.lastLoadError, memory.embeddingsError]
                if previous != current {
                    previous = current
                    await pages.changed(page: "settings", part: "carried")
                }
                guard await iterator.next() != nil else { return }
            }
        }
        Task { @MainActor [cognitionView, pages] in
            var previous: SettingsInnerLifeStatus.State?
            for await change in await cognitionView.changes() {
                guard !Task.isCancelled else { return }
                guard change.reason == "bootstrap" || change.reason.hasPrefix("mind:") || change.reason.hasPrefix("configuration:")
                    || change.reason.hasPrefix("provider_lifecycle:") || change.reason.hasPrefix("reflection:") else { continue }
                await cognitionView.refreshVitals()
                let current = self.innerLifeStatus
                guard previous != current else { continue }
                previous = current
                await pages.changed(page: "settings", part: "inner")
            }
        }
    }

    @MainActor public func settingsChanged(_ keys: Set<String>) async {
        guard let host = try? settingsHost(), let settings = try? SettingsActions.settings(forPage: "settings", host: host) else { return }
        if keys.contains(OwnWork.key) || keys.contains("cognitiveSubstrateEnabled") { await pages.changed(page: "desk") }
        let changed = settings.filter { $0.defaultsKey.map(keys.contains) == true }.map(\.id)
        if changed.contains(where: { Self.parts["inner"]?.contains($0) == true }) { await pages.changed(page: "cognition") }
        for part in Set(changed.map { id in Self.parts.first { $0.value.contains(id) }?.key ?? "app" }) {
            await pages.changed(page: "settings", part: part)
        }
    }

    @MainActor private var innerLifeStatus: SettingsInnerLifeStatus.State {
        SettingsInnerLifeStatus.state(runtime: cognitionView.subconsciousRuntime, reflectionRoute: cognitionView.reflectionRoute)
    }

    @MainActor private func settingsHost() throws -> any SettingsFaceHost {
        guard hasBody,
              let host = ports.appTools(SecurityCenter(dataRoot: dataRoot), false, self).quietHost() as? any SettingsFaceHost,
              host.dataRootOverride == dataRoot else {
            throw PartCallError(code: "settings_unavailable", message: "I can't reach Settings. Open the Mac app and try again.")
        }
        return host
    }

    @MainActor private func settingsKeys() throws -> (summon: String, refused: [String: String]) { try settingsHost().settingsKeys }
    @MainActor private func settingsAppRows() throws -> (update: PartFace.Row, about: [PartFace.Row]) { try settingsHost().settingsAppRows() }

    @MainActor private func settingSnapshots(_ ids: [String]?) async throws -> [QuietSetting.ReadSnapshot] {
        let host = try settingsHost()
        let settings = try SettingsActions.settings(forPage: "settings", host: host) + [Unasked.setting]
        let wanted = ids.map { ids in ids.compactMap { id in settings.first { $0.id == id } } }
            ?? settings.filter { !Self.placed.contains($0.id) && $0.descriptor.editable }
        var read: [QuietSetting.ReadSnapshot] = []
        for setting in wanted {
            try Task.checkCancellation()
            read.append(try await setting.snapshot(host: host))
        }
        return read
    }

    private func settingRows(_ ids: [String]?, part: String) async throws -> [PartFace.Row] {
        var rows: [PartFace.Row] = []
        for snapshot in try await settingSnapshots(ids) { rows.append(try await settingRow(snapshot, part: part)) }
        return rows
    }

    private func settingsLook() async throws -> [PartFace.Section] {
        var rows = try await settingRows(Self.look, part: "look")
        let standing = rows.contains { $0.id == "settings.dark_mode" && $0.control?.on == true }
            && rows.contains { $0.id == "settings.haze_color" && $0.control?.selected == HazeColor.defaultValue.rawValue }
        if !standing {
            let place = rows.firstIndex { $0.id == "settings.haze_color" }.map { $0 + 1 } ?? rows.count
            rows.insert(.init(id: "look.default", title: "Default look", detail: "Dark, with a \(HazeColor.defaultValue.rawValue) haze.",
                              actions: [.init(id: "default", label: "Go back to it", call: .init("settings.default_look"))]), at: place)
        }
        return [.init(id: "look", rows: rows)]
    }

    private func settingsReach() async throws -> [PartFace.Section] {
        let rows = try await settingRows(Self.reach, part: "reach")
        let history = PartFace.Row(id: "notifications.history", title: "Notification history",
                                   detail: "Every note I raised, archived and dismissed ones included, under Earlier on Inbox.", open: "page:inbox")
        return [.init(id: "reach", rows: rows + [history])]
    }

    private func settingsCarried() async throws -> [PartFace.Section] {
        var rows = try await settingRows(Self.carried, part: "carried")
        if let place = rows.firstIndex(where: { $0.id == Self.meaning }), let on = rows[place].control?.on,
           let now = await memory.readEmbeddingSnapshot() {
            let row = rows[place]
            let words: String, held: Bool
            switch now.effectiveBackend {
            case ManagedEmbeddingProvider.coreMLBackend: (words, held) = ("I look for memories by meaning on this Mac.", false)
            case ManagedEmbeddingProvider.mockBackend: (words, held) = ("I find memories by matching words.", on && now.lastLoadError != nil)
            default: (words, held) = ("I can't find memories by meaning right now.", true)
            }
            rows[place] = .init(id: row.id, title: row.title, detail: [words, now.lastLoadError].compactMap { $0 }.joined(separator: "\n"),
                                tone: held ? .failed : nil, control: row.control)
        }
        return [.init(id: "carried", rows: rows)]
    }

    func settingsInnerLife() async throws -> [PartFace.Section] {
        var rows = try await settingRows([Self.innerLife, OwnWork.id], part: "inner")
        if let row = rows.first, let on = row.control?.on {
            if await cognitionView.subconsciousRuntime == nil || !on { await cognitionView.refreshVitals() }
            let now = await innerLifeStatus
            let fix: PartFace.Action? = switch now.recovery {
            case .configureProvider: PartFace.Action(id: "provider", label: "Open Providers", role: .primary, open: "page:providers")
            case .selectModel: PartFace.Action(id: "model", label: "Choose a model", role: .primary, open: "page:personality")
            case .reapply: on ? PartFace.Action(id: "enable", label: "Enable again", role: .primary, call: settingSetCall(Self.innerLife, .bool(true))) : nil
            case nil: nil
            }
            let tone: PartFace.Tone? = switch now.tone {
            case .neutral: on ? .attention : nil
            case .healthy: nil
            case .warning: .attention
            case .unavailable: on ? .failed : nil
            }
            let detail = now.tone == .neutral && on ? "This is on, but my inner life isn't running." : now.detail ?? row.detail
            rows[0] = .init(id: row.id, title: "An inner life", detail: detail, tone: tone, actions: fix.map { [$0] }, control: row.control)
        }
        return [.init(id: "inner", title: "My inner life", rows: rows),
                .init(id: "inner_parts", title: "What runs in it", rows: try await settingRows(Self.innerParts, part: "inner"), folded: true),
                .init(id: "influences", title: "What shapes my replies",
                      footer: "My style can still come through in our chat history. I keep my name, instructions and your preferences.",
                      rows: try await settingRows(Self.influences, part: "inner"))]
    }

    private func settingsShortcuts() async throws -> [PartFace.Section] {
        var rows = try await settingRows(Self.shortcuts, part: "shortcuts")
        let (summon, refused) = try await settingsKeys()
        for place in rows.indices {
            guard let keys = refused[rows[place].id] else {
                if rows[place].id == "settings.global_hotkey", rows[place].control?.on == true, rows[place].detail?.isEmpty != false {
                    rows[place].detail = "Press \(summon) to open chat. Hold to talk."
                }
                continue
            }
            let way = rows[place].id == Self.shotgun ? " Pick another, or use View ▸ Show Shotgun." : ""
            rows[place] = .init(id: rows[place].id, title: rows[place].title,
                                detail: "I can't use \(keys). Another app may already use it." + way,
                                tone: .attention, control: rows[place].control)
        }
        return [.init(id: "shortcuts", rows: rows)]
    }

    private func settingsApp() async throws -> [PartFace.Section] {
        let app = try await settingsAppRows()
        return [.init(id: "app", rows: [app.update] + (try await settingRows(nil, part: "app")) + app.about)]
    }

    private func settingRow(_ snapshot: QuietSetting.ReadSnapshot, part: String) async throws -> PartFace.Row {
        let setting = snapshot.setting
        let call = settingSetCall(setting.id)
        let field: (String) -> PartFace.Control? = {
            setting.id == Self.searchService ? .field($0, placeholder: "Search service address", call: call) : nil
        }
        let find = setting.id == Self.searchService ? [PartFace.Action(id: "find", label: "Find on this Mac", call: settingSetCall(setting.id, .string("auto")))] : nil
        let choose: ([String], String?) -> PartFace.Control = { choices, selected in
            .choice(choices.map { .init(id: $0, label: setting.id == OwnWork.id ? OwnWork(rawValue: $0)?.title ?? $0 : Self.word($0)) }, selected: selected, call: call)
        }
        do {
            let value = try await snapshot.value(dataRoot: dataRoot)
            let control: PartFace.Control?
            switch (setting.kind, value) {
            case _ where !setting.editable: control = nil
            case (.boolean, .bool(let on)):
                control = .toggle(on, confirm: setting.id != Self.meaning ? nil
                    : on ? "Turn off meaning-based memory? I'll update how I search saved memories."
                    : "Turn on meaning-based memory? I'll update how I search saved memories.", call: call)
            case (.choice, .string(let selected)):
                guard let offered = snapshot.choices else { throw QuietSettingError.unavailable("I can't find any choices for \(setting.label).") }
                guard offered.contains(selected) else {
                    throw QuietSettingError.unavailable("That choice is no longer available. Choose another option for \(setting.label).")
                }
                control = choose(offered, selected)
            case (.boolean, _), (.choice, _):
                throw QuietSettingError.unavailable("I can't read the saved setting for \(setting.label).")
            case (_, .string(let text)): control = field(text)
            default: control = nil
            }
            var detail = setting.id == OwnWork.id ? value.stringValue.flatMap(OwnWork.init(rawValue:))?.detail : setting.note
            if part == "inner", setting.id != Self.innerLife, setting.id != ReplyInfluence.voice.key,
               value != .bool(false), value != .string("off"), value != .int(0), !NativeCognitionRuntime.innerLifeIsOn(defaults: .standard) {
                detail = "Paused while my inner life is off."
            } else if setting.id == "settings.daily_reflection_budget", value != .int(0),
                      UserDefaults.standard.object(forKey: "cognitiveSubstrateReflectionEnabled") as? Bool == false {
                detail = "Paused while reflection is off."
            } else if setting.id == "settings.reflection", value == .bool(true),
                      UserDefaults.standard.object(forKey: "cognitiveSubstrateDailyReflectionBudget") as? Int == 0 {
                detail = "Paused because Reflections in 24 hours is zero."
            } else if setting.id == ReplyInfluence.voice.key {
                detail = "I draw on my personality and the way I speak."
            } else if setting.id == ReplyInfluence.associations.key {
                detail = "I bring in passing memories, dreams and what happened since we talked."
            } else if setting.id == ReplyInfluence.feelings.key {
                detail = "My present feelings and echoes of how I sounded."
            }
            return .init(id: setting.id, title: setting.label, detail: detail, value: control == nil ? try Self.text(value) : nil,
                         open: Self.owners[setting.id], actions: find, control: control)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            var repair = setting.editable ? snapshot.choices ?? [] : []
            if case QuietSettingError.unreadable = error, setting.kind == .boolean, setting.editable { repair = ["on", "off"] }
            let control = repair.isEmpty ? field("") : choose(repair, nil)
            return .init(id: setting.id, title: setting.label, detail: error.localizedDescription, tone: .failed,
                         actions: find ?? (control == nil ? [PartFaces.tryAgain(part)] : nil), control: control)
        }
    }

    private static func word(_ choice: String) -> String {
        Unasked(rawValue: choice)?.title ?? ShotgunShortcut(rawValue: choice)?.title ?? (choice == SimpleViewMode.hud ? "HUD" : choice.prefix(1).uppercased() + choice.dropFirst())
    }

    private static func text(_ value: JSONValue) throws -> String {
        switch value {
        case .string(let text): return text.isEmpty ? "Empty" : text
        case .null: return "No value supplied"
        default: return try value.serialize(pretty: false)
        }
    }
}
