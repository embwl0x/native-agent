import SenseCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `QuietLowerOnlySettingsHost.swift` | Settings operations, lower-only rows and checked Slack policy |

@MainActor public protocol QuietLowerOnlySettingsHost: SettingsHost {
    var statusForAgent: String { get }
    var activityCaptureEnabled: Bool { get async throws }
    var activityModelAccessEnabled: Bool { get async throws }
    var restartQuietTelegram: @Sendable () async -> Void { get }
    var restartQuietSlack: @Sendable () async -> Void { get }
    func saveChromeControlEnabled(_ enabled: Bool) async
    func saveKillSwitchEnabled(_ enabled: Bool) async -> Bool
    func setActivityCaptureEnabled(_ enabled: Bool) async
    func setActivityModelAccessEnabled(_ enabled: Bool) async
    var activityTitleCapture: String { get async throws }
    func setActivityTitleCapture(_ choice: String) async throws
    var activityRetentionDays: Int { get async throws }
    func setActivityRetentionDays(_ days: Int) async throws
    var activityExclusions: [String] { get }
    func removeActivityExclusion(_ bundleID: String) async throws
    func configureQuietTelegram(chats: [String], users: [String], mention: Bool, enabled: Bool) async throws
    func refreshQuietTelegram() async
    func slackIsEnabled() async throws -> Bool
    func slackIngressPolicy(dataRoot: URL) async throws -> (allowedChannelIds: Set<String>, allowedUserIds: Set<String>, requireMention: Bool)
    func saveSlackIngress(channels: Set<String>, users: Set<String>, mention: Bool, dataRoot: URL) async -> (ok: Bool, error: String?)
    func refreshQuietConnectors() async
}

@MainActor private final class QuietSlackPolicyRead {
    typealias Policy = (allowedChannelIds: Set<String>, allowedUserIds: Set<String>, requireMention: Bool)
    private let load: @MainActor @Sendable () async throws -> Policy
    private var pending: Task<Policy, Error>?
    init(load: @escaping @MainActor @Sendable () async throws -> Policy) { self.load = load }
    func value() async throws -> Policy {
        if let pending { return try await pending.value }
        let task = Task { try await self.load() }
        pending = task
        return try await task.value
    }
    func invalidate() { pending = nil }
}

extension QuietLowerOnlySettingsHost {
    public func lowerOnlyRows(forPage page: String?) throws -> [QuietSetting] {
        let root = dataRootOverride ?? PersistenceCore.defaultDataRoot()
        let peerRows: [QuietSetting]
        if page == nil || page == "trust" || page == "connectors" {
            do {
                let peers = try AgentPeerStore(dataRoot: root).list()
                peerRows = peerLowerOnlyRows(forPage: page, connectedPeers: peers, root: root)
            } catch where page == "trust" {
                peerRows = [QuietSetting(id: "trust.agent_elevation", page: "trust", label: "Connected agent permissions", kind: .boolean,
                    read: { _ in throw error })]
            } catch where page == "connectors" {
                peerRows = [QuietSetting(id: "agent.reads_desk", page: "connectors", label: "Reads my Desk", kind: .boolean,
                    read: { _ in throw error })]
            }
        } else {
            peerRows = []
        }
        return lowerOnlyRows(root: root, peerRows: peerRows)
    }

    public func lowerOnlyRows(forPage page: String?, connectedPeers: [AgentPeerContact]) -> [QuietSetting] {
        let root = dataRootOverride ?? PersistenceCore.defaultDataRoot()
        return lowerOnlyRows(root: root, peerRows: peerLowerOnlyRows(forPage: page, connectedPeers: connectedPeers, root: root))
    }

    private func lowerOnlyRows(root: URL, peerRows: [QuietSetting]) -> [QuietSetting] {
        trustLowerOnlyRows(root: root) + peerRows + macIntegrationLowerOnlyRows(root: root)
            + telegramLowerOnlyRows(root: root) + slackLowerOnlyRows(root: root)
    }

    private static func macPresetValue(_ policy: TrustPolicy) -> JSONValue {
        if TrustAccessModeCapabilityCatalog.fullMacGrantIsActive(policy) { return .string(MacIntegrationPreset.full.rawValue) }
        return TrustAccessModeCapabilityCatalog.effectiveMacControlPolicy(policy)
            .map { .string(TrustAccessModeCapabilityCatalog.macIntegrationPreset(for: $0).rawValue) } ?? .null
    }

    private func trustLowerOnlyRows(root: URL) -> [QuietSetting] {
        var rows: [QuietSetting] = []
        rows.append(SettingsActions.lowerOnly(
            id: "trust.chrome_control", page: "trust", label: "Chrome control in narrower modes",
            whereUserDoesIt: "Trust → This Mac → Chrome control",
            note: "This is the saved switch for narrower modes. Full Mac allows Chrome while that standing is on; the extension must still be connected.",
            read: { _ in
                guard let policy = self.trustPolicy else { throw QuietSettingError.unavailable("""
                    Trust policy is unavailable. Read Trust and repair its saved policy before changing Chrome control.
                    """) }
                return policy.chromeControlPolicy?.enabled ?? false
            },
            write: { _, enabled, context in await self.saveChromeControlEnabled(enabled) }
        ).onTab("mac"))
        rows.append(SettingsActions.lowerOnly(
            id: "trust.pause_everything", page: "trust", label: "Pause everything", safe: true,
            whereUserDoesIt: "Trust → What I may do → Pause everything",
            note: "On, the agent can talk but not act until the user lifts it; what the user presses still works.",
            read: { _ in try await SecurityCenter(dataRoot: root).status(limit: 1).killSwitchEnabled },
            write: { _, enabled, context in
                guard await self.saveKillSwitchEnabled(enabled) else {
                    throw QuietSettingError.unavailable(
                        "Pause everything was not saved: \(self.statusForAgent). Check \(AppToolExecutor.doorDoctor), then try again.")
                }
            }
        ))
        rows.append(SettingsActions.lowerOnly(
            id: "trust.activity_capture", page: "trust", label: "Activity capture",
            whereUserDoesIt: "Trust → Activity capture",
            note: "Off stops recording which app and window are in front. What was recorded stays.",
            read: { _ in try await self.activityCaptureEnabled },
            write: { _, enabled, context in await self.setActivityCaptureEnabled(enabled) }
        ).onTab("features"))
        rows.append(SettingsActions.lowerOnly(
            id: "trust.activity_model_access", page: "trust", label: "Let the agent read activity",
            whereUserDoesIt: "Trust → Activity capture",
            note: "Live access can stay on without recording. Full Mac allows it. History also requires recording.",
            read: { _ in
                let fullMac = (await AppToolExecutor.freshQuietPosture(dataRoot: root))?.name == AppToolExecutor.fullMacModeName
                let modelAccess = try await self.activityModelAccessEnabled
                return modelAccess || fullMac
            },
            write: { _, enabled, context in
                if !enabled,
                   (await AppToolExecutor.freshQuietPosture(dataRoot: root))?.name == AppToolExecutor.fullMacModeName {
                    throw QuietSettingError.unavailable(
                        "Full Mac still allows trusted activity queries. Lower trust.preset before turning this access off.")
                }
                await self.setActivityModelAccessEnabled(enabled)
            }
        ).onTab("features"))
        rows.append(QuietSetting(
            id: "trust.activity_titles", page: "trust", label: "Window titles recorded", kind: .choice,
            choices: SettingsActions.activityTitleChoices,
            note: "apps: app names only; windows: window titles; browsers: window and browser titles. Titles may reveal private information.",
            ownerOnly: true,
            read: { _ in .string(try await self.activityTitleCapture) },
            write: { _, value, context in
                try await self.setActivityTitleCapture(SettingsActions.choiceValue(value, "Window titles recorded", SettingsActions.activityTitleChoices))
            }
        ).onTab("features"))
        rows.append(QuietSetting(
            id: "trust.activity_retention", page: "trust", label: "Keep activity history for (days)", kind: .choice,
            choices: SettingsActions.activityRetentionChoices,
            note: "Older history is deleted at cleanup.", ownerOnly: true,
            read: { _ in .string(String(try await self.activityRetentionDays)) },
            write: { _, value, context in
                let choice = try SettingsActions.choiceValue(value, "Keep activity history for", SettingsActions.activityRetentionChoices)
                guard let days = Int(choice) else { throw QuietSettingError.badValue("Keep activity history for takes a number of days.") }
                try await self.setActivityRetentionDays(days)
            }
        ).onTab("features"))
        for bundleID in activityExclusions {
            rows.append(QuietSetting(
                id: "trust.activity_excluded_\(bundleID)", page: "trust", label: "\(bundleID) excluded from activity capture", kind: .boolean,
                note: "Off records this app again. Excluding an app is Trust's Exclude an app, chosen on the Mac.", ownerOnly: true,
                read: { _ in .bool(self.activityExclusions.contains(bundleID)) },
                write: { _, value, context in
                    guard !(try SettingsActions.boolValue(value, "\(bundleID) excluded")) else {
                        throw QuietSettingError.badValue("An app is excluded through Trust's Exclude an app on the Mac; this switch only lets it back in.")
                    }
                    try await self.removeActivityExclusion(bundleID)
                }
            ).onTab("features"))
        }
        rows.append(QuietSetting(
            id: "trust.mac_preset", page: "trust", label: "Mac access preset", kind: .choice,
            choices: SettingsActions.macPresetChoices,
            note: "off, watch, assistant, or full, which is Full Mac.", ownerOnly: true,
            read: { _ in
                guard let policy = self.trustPolicy else { throw QuietSettingError.unavailable("""
                    Trust policy is unavailable. Read Trust and repair its saved policy before reading the Mac access preset.
                    """) }
                return Self.macPresetValue(policy)
            },
            write: { _, value, context in
                let preset = try SettingsActions.choiceValue(value, "Mac access preset", SettingsActions.macPresetChoices)
                let patch = TrustPolicyActions.macIntegrationPatch(preset).mapValues { JSONValue(fromFoundation: $0) }
                if let restore = context.detail.restoring, restore != patch {
                    throw QuietSettingError.unavailable("The preset no longer restores that policy.")
                }
                let write = try await TrustCenter(dataRoot: root).writeSetting(patch, expecting: context.detail.expecting, guardedByLockedPolicy: nil)
                let prior = Self.macPresetValue(write.previous).stringValue
                let inverse = prior.map { TrustPolicyActions.macIntegrationPatch($0).mapValues { JSONValue(fromFoundation: $0) } }
                context.detail.record(write, reversible: inverse == write.before) { Self.macPresetValue($0) }
                self.applySavedTrustPolicy(write.policy, status: "Mac access saved")
            }
        ).onTab("mac"))
        return rows
    }

    private func peerLowerOnlyRows(forPage page: String?, connectedPeers: [AgentPeerContact], root: URL) -> [QuietSetting] {
        var rows: [QuietSetting] = []
        if page == nil || page == "trust" {
            let peers = AgentPeerStore(dataRoot: root)
            for peer in connectedPeers {
                rows.append(SettingsActions.lowerOnly(
                    id: "trust.agent_elevation_\(peer.id)", page: "trust",
                    label: "\(peer.name) may use your permissions",
                    whereUserDoesIt: "Trust → Connected agents → \(peer.name)",
                    read: { _ in
                        guard let current = try await Task.detached(operation: { try peers.list().first { $0.id == peer.id } }).value else {
                            throw QuietSettingError.unavailable("\(peer.name) is no longer in the checked contact list. Read connected agents again.")
                        }
                        return current.elevationAllowed
                    },
                    write: { _, allowed, context in
                        guard try peers.setElevation(peerID: peer.id, allowed: allowed) != nil else {
                            throw QuietSettingError.unavailable(
                                "\(peer.name) is no longer a connected agent. Read app {page:\"connectors\"} for the current list.")
                        }
                    }
                ))
            }
        }
        let table = AgentPeerStore(dataRoot: root)
        for peer in connectedPeers where peer.canReadTable {
            let id = peer.id, name = peer.name
            rows.append(SettingsActions.lowerOnly(
                id: "agent.reads_desk_\(id)", page: "connectors",
                label: "\(name) reads my Desk",
                whereUserDoesIt: "Connectors → \(name) → Reads my Desk",
                note: "At the table, it reads my Desk and the pieces laid on it through its own connection; it changes nothing and asks me instead.",
                read: { _ in
                    guard let current = try await Task.detached(operation: { try table.list().first { $0.id == id } }).value else {
                        throw QuietSettingError.unavailable("\(name) is no longer in the checked contact list. Read app {page:\"connectors\"} again.")
                    }
                    return current.readsDesk == true
                },
                write: { _, on, _ in
                    guard try await Task.detached(operation: { try table.setReadsDesk(peerID: id, on: on) }).value != nil else {
                        throw QuietSettingError.unavailable("\(name) is no longer a contact. Read app {page:\"connectors\"} for the current list.")
                    }
                }
            ))
        }
        return rows
    }

    private func macIntegrationLowerOnlyRows(root: URL) -> [QuietSetting] {
        var rows: [QuietSetting] = []
        let store = MacIntegrationPermissionStore(dataRoot: root)
        let setIntegration: @MainActor @Sendable (String, String, String, JSONValue, Bool?, Bool?, QuietSettingWrite) async throws -> Void = {
            integration, name, setting, value, read, write, context in
            let decided = SettingsActions.personDecided(setting: setting, value: value, turn: context.turn)
            let owns = try await TrustCenter(dataRoot: root).agentOwnsLevers(turn: context.turn)
            let onlyRemovingAxes = !decided && !owns
            let act = decided ? context.turn.personAct : nil
            let door = act?.door
            do {
                if door == "phone", let device = act?.device {
                    try await store.setWithReceipt(
                        integrationId: integration, read: read, write: write, actionID: UUID().uuidString.lowercased(), surface: "ios_icloud",
                        provenance: .signedIOS(clientID: device), onlyRemovingAxes: onlyRemovingAxes)
                } else if let door, door != "mac" {
                    try await store.setWithReceipt(
                        integrationId: integration, read: read, write: write, actionID: UUID().uuidString.lowercased(),
                        surface: door + "_face", provenance: .local(decidedBy: door + "_face"), onlyRemovingAxes: onlyRemovingAxes)
                } else {
                    try await store.set(integrationId: integration, read: read, write: write, onlyRemovingAxes: onlyRemovingAxes)
                }
            } catch MacIntegrationPermissionStoreError.wouldGainAxes(let gained) {
                if let refused = await SettingsActions.usersCall("Giving \(name) \(gained.joined(separator: " and ")) access", "Trust → Apps and features → \(name)",
                    setting: setting, value: value, dataRoot: root, turn: context.turn) {
                    throw refused
                }
                throw MacIntegrationPermissionStoreError.wouldGainAxes(gained)
            }
        }
        for integration in MacIntegrationID.all {
            let name = MacIntegrationID.displayName(for: integration)
            let axes = (MacIntegrationID.supportsRead(integration) ? ["read"] : [])
                + (MacIntegrationID.supportsWrite(integration) ? ["write"] : [])
            let choices = ["off"] + axes + (axes.count == 2 ? ["read_write"] : [])
            let current: @MainActor @Sendable () async throws -> Set<String> = {
                let snapshot = try await store.snapshotChecked()
                var on = Set<String>()
                if axes.contains("read"), snapshot.allows(integration, mode: .read) { on.insert("read") }
                if axes.contains("write"), snapshot.allows(integration, mode: .write) { on.insert("write") }
                return on
            }
            let wants: @Sendable (JSONValue) -> Set<String>? = { value in
                guard case .string(let raw) = value,
                      let wanted = choices.first(where: { $0 == raw.trimmingCharacters(in: .whitespaces).lowercased() })
                else { return nil }
                return wanted == "read_write" ? ["read", "write"] : wanted == "off" ? [] : [wanted]
            }
            let id = "trust.mac_integration_\(integration)"
            let users: @Sendable (Set<String>, Set<String>, JSONValue, Turn) async -> QuietSettingError? = { want, now, value, turn in
                let gained = want.subtracting(now)
                return gained.isEmpty ? nil : await SettingsActions.usersCall(
                    "Giving \(name) \(gained.sorted().joined(separator: " and ")) access", "Trust → Apps and features → \(name)",
                    setting: id, value: value, dataRoot: root, turn: turn)
            }
            rows.append(QuietSetting(
                id: id, page: "trust",
                label: "\(name) access", kind: .choice, choices: choices,
                note: "You may take access away; giving it back is yours under Full Mac unless an untrusted voice steers the turn; "
                    + "below Full Mac your call asks the user. "
                    + "Full Mac respects these switches, including their shipped defaults.",
                read: { _ in
                    let on = try await current()
                    return .string(on.isEmpty ? "off" : axes.filter { on.contains($0) }.joined(separator: "_"))
                },
                write: { _, value, context in
                    guard let want = wants(value) else { return }
                    try await setIntegration(integration, name, id, value, want.contains("read"), want.contains("write"), context)
                },
                check: { _, value, turn in
                    guard let want = wants(value) else {
                        return .badValue("\(name) access takes one of: \(choices.joined(separator: ", ")).")
                    }
                    do { return await users(want, try await current(), value, turn) }
                    catch { return .unavailable(error.localizedDescription) }
                }
            ))
            for mode in axes {
                let axisID = "\(id)_\(mode)"
                let label = "\(name) \(mode == "read" ? "Read" : "Write")"
                rows.append(QuietSetting(
                    id: axisID, page: "trust", label: label, kind: .boolean,
                    note: "One axis of \(name) access. You may turn it off; turning it on is yours under Full Mac unless an untrusted voice "
                        + "steers the turn; below Full Mac your call asks the user. Off fences Full Mac too.",
                    read: { _ in .bool(try await current().contains(mode)) },
                    write: { _, value, context in
                        let on = try SettingsActions.boolValue(value, label)
                        try await setIntegration(integration, name, axisID, value, mode == "read" ? on : nil, mode == "write" ? on : nil,
                                                 context)
                    },
                    check: { _, value, turn in
                        let on: Bool
                        do { on = try SettingsActions.boolValue(value, label) } catch { return error as? QuietSettingError }
                        guard on else { return nil }
                        do {
                            guard !(try await current().contains(mode)) else { return nil }
                            return await SettingsActions.usersCall("Turning \(label) on", "Trust → Apps and features → \(name)", setting: axisID, value: value,
                                                                 dataRoot: root, turn: turn)
                        } catch { return .unavailable(error.localizedDescription) }
                    }
                ))
            }
        }
        return rows
    }

    private func telegramLowerOnlyRows(root: URL) -> [QuietSetting] {
        var rows: [QuietSetting] = []
        let telegram: @Sendable () throws -> TelegramConfig = {
            guard let saved = try TelegramConfig.loadSavedConfiguration(dataRoot: root, resolveCredential: false) else {
                throw QuietSettingError.unavailable("""
                    Telegram has no saved settings. Set it up in Connectors → Telegram first.
                    """)
            }
            return saved
        }
        let saveTelegram: @MainActor @Sendable (
            QuietSettingWrite,
            _ change: (inout Bool, inout Bool, inout [String], inout [String]) -> Void
        ) async throws -> Void = { context, change in
            let saved = try telegram()
            var enabled = saved.enabled, mention = saved.requireMention
            var chats = saved.allowedChatIds.sorted().map(String.init)
            var users = saved.allowedUserIds.sorted().map(String.init)
            change(&enabled, &mention, &chats, &users)
            let removed = Set(saved.allowedChatIds.map(String.init)).union(saved.allowedUserIds.map(String.init))
                .subtracting(chats).subtracting(users).sorted()
            try await self.configureQuietTelegram(chats: chats, users: users, mention: mention, enabled: enabled)
            let restart = self.restartQuietTelegram
            Task.detached {
                await TelegramTurns.shared.restartWhenIdle(restart)
            }
            await self.refreshQuietTelegram()
            context.detail.record("takes_effect", .string(
                "Saved now; Telegram picks it up once every running Telegram turn, this one included, has finished."))
            if !enabled {
                context.detail.record("locks_out", .string(
                    "Telegram is off: nobody, the user included, reaches the bot until they turn it back on at the Mac. Tell them."))
            } else if chats.isEmpty && users.isEmpty {
                context.detail.record("locks_out", .string(
                    "Both allowlists are empty: nobody, the user included, reaches the bot until they add an ID back at the Mac. Tell them."))
            } else if !removed.isEmpty {
                context.detail.record("locks_out", .string(
                    "\(removed.joined(separator: ", ")) no longer reach the bot. If one was the user's, they are locked out of "
                    + "Telegram until they add it back at the Mac. Tell them."))
            }
        }
        rows.append(SettingsActions.lowerOnly(
            id: "telegram.enabled", page: "telegram", label: "Telegram",
            whereUserDoesIt: "Connectors → Telegram",
            note: "Off stops the bot answering; the token stays saved.",
            read: { _ in try telegram().enabled },
            write: { _, on, context in try await saveTelegram(context) { enabled, _, _, _ in enabled = on } }
        ))
        rows.append(SettingsActions.lowerOnly(
            id: "telegram.require_mention", page: "telegram", label: "Only answer when mentioned in a group",
            safe: true, whereUserDoesIt: "Connectors → Telegram → Only answer when mentioned in a group",
            read: { _ in try telegram().requireMention },
            write: { _, on, context in try await saveTelegram(context) { _, mention, _, _ in mention = on } }
        ))
        rows.append(SettingsActions.narrowOnly(
            id: "telegram.allowed_chat_ids", page: "telegram", label: "Allowed chat IDs",
            whereUserDoesIt: "Connectors → Telegram → Allow a chat",
            note: "With both lists empty nobody reaches the bot.",
            read: { _ in try telegram().allowedChatIds.sorted().map(String.init) },
            write: { _, ids, context in try await saveTelegram(context) { _, _, chats, _ in chats = ids } }
        ))
        rows.append(SettingsActions.narrowOnly(
            id: "telegram.allowed_user_ids", page: "telegram", label: "Allowed user IDs",
            whereUserDoesIt: "Connectors → Telegram → Allow a user",
            note: "With both lists empty nobody reaches the bot.",
            read: { _ in try telegram().allowedUserIds.sorted().map(String.init) },
            write: { _, ids, context in try await saveTelegram(context) { _, _, _, users in users = ids } }
        ))
        return rows
    }

    private func slackLowerOnlyRows(root: URL) -> [QuietSetting] {
        var rows: [QuietSetting] = []
        let slack = QuietSlackPolicyRead { try await self.slackIngressPolicy(dataRoot: root) }
        let saveSlack: @MainActor @Sendable (Set<String>, Set<String>, Bool, QuietSettingWrite) async throws -> Void = { channels, users, mention, context in
            guard try await self.slackIsEnabled() else {
                throw QuietSettingError.unavailable(
                    "Slack is off, so it reaches nobody and there is nothing to narrow. Turning it on is the user's.")
            }
            guard !channels.isEmpty || !users.isEmpty else {
                throw QuietSettingError.unavailable(
                    "Slack needs at least one allowed channel or user. To cut Slack off entirely, use connector.off with id slack.")
            }
            let result = await self.saveSlackIngress(channels: channels, users: users, mention: mention, dataRoot: root)
            slack.invalidate()
            guard result.ok else {
                throw QuietSettingError.unavailable((result.error ?? "Slack's save failed.") + " Nothing was changed.")
            }
            await self.restartQuietSlack()
            await self.refreshQuietConnectors()
        }
        rows.append(SettingsActions.lowerOnly(
            id: "slack.require_mention", page: "connectors", label: "Slack: require an @mention in channels",
            safe: true, whereUserDoesIt: "Connectors → Slack → Who can message your agent",
            read: { _ in try await slack.value().requireMention },
            write: { _, on, context in
                slack.invalidate()
                let policy = try await slack.value()
                try await saveSlack(policy.allowedChannelIds, policy.allowedUserIds, on, context)
            }
        ))
        rows.append(SettingsActions.narrowOnly(
            id: "slack.allowed_channel_ids", page: "connectors", label: "Slack allowed channel IDs",
            whereUserDoesIt: "Connectors → Slack → Who can message your agent",
            read: { _ in try await slack.value().allowedChannelIds.sorted() },
            write: { _, ids, context in
                slack.invalidate()
                let policy = try await slack.value()
                try await saveSlack(Set(ids), policy.allowedUserIds, policy.requireMention, context)
            }
        ))
        rows.append(SettingsActions.narrowOnly(
            id: "slack.allowed_user_ids", page: "connectors", label: "Slack allowed user IDs",
            whereUserDoesIt: "Connectors → Slack → Who can message your agent",
            read: { _ in try await slack.value().allowedUserIds.sorted() },
            write: { _, ids, context in
                slack.invalidate()
                let policy = try await slack.value()
                try await saveSlack(policy.allowedChannelIds, Set(ids), policy.requireMention, context)
            }
        ))
        return rows
    }
}
