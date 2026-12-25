import MacNerves
import ProviderRouting
import AppKit
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `NativeAgentEngine+TrustFace.swift` | Trust by its parts, in one order whatever their state: what I may do and what decides it (Standing, files, backups, unattended work, Pause everything, the locks), this Mac, chat, apps, macOS grants, activity, agents, then the security record and your data, each read when opened |

extension NativeAgentEngine {
    @MainActor func watchTrust() async {
        func root(_ paths: String...) -> [URL] { paths.map { dataRoot.appendingPathComponent($0) } }
        let switches = root("security/mac_integration_permissions.json")
        let grants = [MacIntegrationFacade.SystemStatusesDidChange.name, NSApplication.didBecomeActiveNotification, MacIntegrationPermissionStore.DidChange.name]
        await watch(page: "trust", title: "Trust", line: "What I may do on my own.", parts: [
            .init("policy", "My saved permissions", in: "access", "What I may do", also: [
                .init(id: "mac", title: "This Mac", style: .list, rows: []), .init(id: "chat", title: "In chat", style: .list, rows: []),
            ], paths: root("trust/policy.json"),
                notifications: [ChromeControlRuntime.ConnectionDidChange.name, SettingsActions.TrustVoicePreferenceDidChange.name,
                                ActivityWatchController.DidChange.name],
                read: { try await self.trustPolicySections() }),
            .init("apps", "Apps and features", in: "integrations", "Apps and features", paths: switches,
                notifications: grants + [GrantedSenses.DidRead.name], signalled: false,
                read: { [try await self.trustAppsFace()] }),
            .init("grants", "macOS grants", in: "system", "macOS grants", paths: switches, notifications: grants + [MacIntegrationFacade.MailReadinessDidChange.name], signalled: false,
                renew: { [macIntegration] in await macIntegration.refresh() }, read: { [await self.trustGrantsFace()] }),
            .init("activity", "Activity capture", in: "activity", "Activity capture",
                paths: root("trust/policy.json") + [ActivityWatchPaths.policyURL(dataRoot: dataRoot)],
                notifications: [ActivityWatchController.DidChange.name], read: { [await self.trustActivityFace()] }),
            .init("agents", "Connected agents", in: "peers", "Connected agents",
                paths: root("agents/peers.json", AgentConversationStore.relativePath, "agents/discovery.json", "agents/recipes/", "chat/sessions.json")
                    + [AgentLocalHealth.url(dataRoot)],
                notifications: [ChatGPTDotIPCTransport.DidChange.name, ContactThreadReadouts.ContactsDidChange.name],
                renew: { [contacts] in _ = try? await contacts.refresh() }, read: { [try await self.trustAgentsFace()] }),
            .init("record", "Security", in: "security", "Security",
                paths: root("workflows/approvals/requests.json", "trust/policy.json", "telegram/config.json", "paired_phones.json", "agents/peers.json",
                            "connectors/registry.json") + [TransportAllowlist.slackMetadataPath(dataRoot: dataRoot)],
                notifications: [SecurityCenter.ConsentDidWrite.name, MacControl.AuditDidWrite.name], read: { [Self.trustRecordRows] }),
            .init("data", "Your data", in: "data", "Your data", paths: root("backups/copies.json"),
                notifications: [CopyKeeper.DidChange], read: { [try await self.trustDataSection()] }),
        ])
        await pages.register(page: "trust", contains: { Self.trustItems.contains($0) || Self.isCopyItem($0) }, item: { [self] item, request in try await trustItemFace(item, request: request) })
    }

    @concurrent private func trustPolicySections() async throws -> [PartFace.Section] {
        let center = TrustCenter(dataRoot: dataRoot)
        let raw: [String: JSONValue], policy: TrustPolicy, saved: [String: JSONValue]
        do {
            (raw, policy) = try await trust.checkedPolicy()
            saved = try center.loadSavedPolicyChecked()
        } catch is CancellationError { throw CancellationError() }
        catch {
            return [.init(id: "access", rows: [.init(id: "policy.repair", title: "My saved permissions",
                detail: "I couldn't read these. " + error.localizedDescription + " Authorizing Safe keeps the damaged policy beside trust/policy.json first. Only you can do this.",
                tone: .failed, actions: [.init(id: "authorize_safe", label: "Authorize Safe", role: .destructive, call: .init("trust.authorize_safe")),
                    PartFaces.tryAgain("policy", beside: true)])])]
        }
        let change = TrustChange(center: center, saved: saved, before: try center.policy(after: [:], on: saved),
                                 activity: try? await activityWatch.settingsReading().policy.get())
        let full = TrustAccessModeCapabilityCatalog.fullMacGrantIsActive(policy)
        return [try trustAccessSection(policy, raw: raw, full: full, change: change), try await trustMacSection(policy, full: full, change: change),
                Self.trustChatSection(policy)]
    }

    private static let askedWorkGoesOn = "Work you asked me to finish can keep going. Stop it on its row."

    private func trustAccessSection(_ policy: TrustPolicy, raw: [String: JSONValue], full: Bool, change: TrustChange) throws -> PartFace.Section {
        let mode = TrustAccessModeCapabilityCatalog.agentAccessMode(from: policy)
        let preset = MobileTrustAction.Preset.matching(policy: policy, accessMode: mode)
        let customWords: [String: String] = ["read_only": "read only", "workspace": "your workspace folders", "full": "full Mac"]
        let standings = try MobileTrustAction.Preset.allCases.map { preset -> PartFace.Control.Option in
            let asks = "Set my standing to " + preset.title + "?" + (preset == .fullMac ? "\n\n" + MobileTrustAction.fullMacMessage : "")
            return .init(id: preset.rawValue, label: preset.title, confirm: try change.question(asks, preset.patch, standing: false))
        }
        var rows: [PartFace.Row] = [.init(id: "trust.preset", title: "Standing",
            detail: (preset?.summary ?? "Custom: " + (customWords[mode] ?? "asks before it changes things"))
                + (full ? ". Full Mac stays on until you change it. " + PermissionLaw.fullMacSteeredTurn : ""),
            control: .choice(standings, selected: preset?.rawValue, confirm: "Apply the selected standing? If you select Full Mac:\n" + MobileTrustAction.fullMacMessage,
                call: settingSetCall("trust.preset")))]
        rows += TrustGuardrailSummary.rows(policy: policy, accessMode: mode)
        rows.append(full ? .init(id: "trust.unattended_work", title: "Let me work unattended",
                detail: "Full Mac allows it. " + Self.askedWorkGoesOn + " Choose how often in Settings › My inner life › " + OwnWork.label + ".",
                value: "On", open: "page:settings")
            : trustFaceToggle("trust.unattended_work", "Let me work unattended", policy.enableAutonomy,
                "Scheduled helpers and background improvement. Run once still works either way because you asked. " + Self.askedWorkGoesOn))
        let paused = PermissionLaw.pauseEnabled(policy: raw)
        var pause = trustFaceToggle("trust.pause_everything", "Pause everything", paused,
            "On, I can talk but not act until you lift it. What you press yourself still works.", safe: true)
        if paused { pause = .init(id: pause.id, title: pause.title, detail: pause.detail, tone: .attention, control: pause.control) }
        rows.append(pause)
        let levers = Result { try AppActions.all.compactMap { action in action.lever.map { (name: $0.name, asks: $0.asks) } } }
        rows += TrustLockCard.rows(posture: TrustAccessModeCapabilityCatalog.posture(policy), levers: levers)
        return .init(id: "access", rows: rows)
    }

    private func trustMacSection(_ policy: TrustPolicy, full: Bool, change: TrustChange) async throws -> PartFace.Section {
        let macDoor = ["mac"]
        var rows: [PartFace.Row] = []
        if let mac = policy.macControlPolicy {
            let preset = full ? MacIntegrationPreset.full
                : TrustAccessModeCapabilityCatalog.effectiveMacControlPolicy(policy).map { TrustAccessModeCapabilityCatalog.macIntegrationPreset(for: $0) }
            let offered = try ([MacIntegrationPreset.off, .watch, .assistant] + (preset == .full ? [.full] : [])).map { choice -> PartFace.Control.Option in
                let name = choice.rawValue.capitalized
                let (label, asks) = switch choice {
                case .off: (name, "Turn Mac control off?")
                case .full: (full ? "Full Mac" : "Everything", "Set my standing to Full Mac?\n\n" + MobileTrustAction.fullMacMessage)
                case .watch, .assistant: (name, "Set Mac control to " + name + "?")
                }
                return .init(id: choice.rawValue, label: label,
                             confirm: try change.question(asks, TrustPolicyActions.macIntegrationPatch(choice.rawValue)))
            }
            let held = TrustGuardrailSummary.macControl(policy)
            rows.append(.init(id: "trust.mac_preset", title: "Controlling your Mac", detail: held.detail, value: held.value,
                control: .choice(offered, selected: preset?.rawValue, confirm: "Apply the selected Mac access? If you select Full Mac:\n" + MobileTrustAction.fullMacMessage,
                    call: settingSetCall("trust.mac_preset"))))
            var switches = [trustFaceToggle("trust.mac_control", "Mac control", mac.enabled, mac.enabled ? nil : "Off, none of its kinds run.",
                asks: try change.question("Turn Mac control on?", SettingsActions.macControlPatch(.enabled, enabled: true)))]
            for kind in TrustChange.macKinds(mac) {
                guard let id = kind.id else { continue }
                let on = change.keeps(kind.field) ?? kind.on
                let waits: String? = kind.field == .shellAllowed && !policy.developerMode ? "developer mode"
                    : mac.enabled ? nil : "Mac control"
                switches.append(trustFaceToggle("trust.mac_control_" + id, kind.name, on,
                    waits.map { on ? "Waiting for " + $0 + "." : "Needs " + $0 + "." }, asks: try change.question("Turn " + kind.name + " on?", SettingsActions.macControlPatch(kind.field, enabled: true))))
            }
            if full {
                if let chrome = policy.chromeControlPolicy {
                    switches.append(trustFaceToggle("saved.chrome_control", "Chrome control", chrome.enabled, setting: "trust.chrome_control"))
                }
                switches.append(trustFaceToggle("saved.unattended_work", "Let me work unattended", policy.enableAutonomy, setting: "trust.unattended_work"))
                rows.append(.init(id: "mac.saved", title: "Your own switches, for a narrower standing",
                    detail: "What you leave on can stay on when you choose another standing.",
                    rows: switches))
            } else { rows += switches }
        } else {
            rows.append(.init(id: "trust.mac_preset", title: "Controlling your Mac", detail: "My saved policy says nothing about Mac control.", tone: .failed))
        }
        rows.append(.init(id: "trust.developer_mode", title: "Developer mode",
            detail: "Destructive actions on this Mac; the riskiest setting. Standing sets it.", value: policy.developerMode ? "On" : "Off"))
        rows.append(await trustChromeRow(policy, full: full))
        rows.append(.init(id: "mac.workbench", title: "Mac control workbench", detail: "Freeform commands use the Mac's native workbench.",
            actions: [.init(id: "workbench", label: "Open workbench on this Mac", doors: macDoor, call: .init("trust.workbench"))]))
        return .init(id: "mac", footer: full ? "Full Mac decides all of this until you change my standing."
            : "Each switch saves immediately. File rules, macOS grants and Trust still apply.", rows: rows)
    }

    private func trustChromeRow(_ policy: TrustPolicy, full: Bool) async -> PartFace.Row {
        var extensionWords = "I have no reading of the extension yet.", ready = false
        for await state in await chrome.connectionStates() {
            switch state {
            case .connected: (extensionWords, ready) = ("The extension is connected.", true)
            case .disconnected: extensionWords = "The extension isn't connected."
            case .extensionNotLoaded: extensionWords = "The extension isn’t set up in Chrome yet."
            }
            break
        }
        let issue = ready ? nil : ChromeExtensionFolder.setupIssue
        if let issue { extensionWords = issue }
        let setup: [PartFace.Action] = issue == nil ? [
            .init(id: "setup_chrome", label: ready ? "Set up Chrome again" : BrowserConnectionMirror.wasConnected ? "Reconnect Chrome" : "Set up Chrome on this Mac", doors: ["mac"],
                  call: .init("browser.chrome_setup"))
        ] : []
        guard !full else {
            return .init(id: "trust.chrome_control", title: "Chrome control", detail: "Full Mac allows it. " + extensionWords, value: "On", actions: setup)
        }
        guard let saved = policy.chromeControlPolicy else {
            return .init(id: "trust.chrome_control", title: "Chrome control", detail: "My saved policy says nothing about Chrome. " + extensionWords,
                         tone: .failed, actions: setup)
        }
        let toggle = trustFaceToggle("trust.chrome_control", "Chrome control", saved.enabled,
            issue ?? ("I use inactive tabs in my group while you stay signed in. Selecting a tab gives it back to you. " + extensionWords))
        return .init(id: toggle.id, title: toggle.title, detail: toggle.detail, actions: setup, control: toggle.control)
    }

    private static func trustChatSection(_ policy: TrustPolicy) -> PartFace.Section {
        var rows: [PartFace.Row]
        if let multimodal = policy.multimodalPolicy {
            rows = [
                trustFaceToggle("trust.screen_capture", "Allow screen capture", multimodal.screen_capture,
                    "I capture your screen when you click the camera button in Chat."),
                trustFaceToggle("trust.image_generation", "Allow image generation", multimodal.image_generation_openai,
                    "I make images when you ask for one."),
            ]
        } else {
            rows = [.init(id: "trust.screen_capture", title: "Screen capture and image generation",
                          detail: "My saved policy says nothing about them.", tone: .failed)]
        }
        if let saved = UserDefaults.standard.object(forKey: "voiceAutoRead"), !(saved is Bool) {
            rows.append(.init(id: "chat.read_replies_aloud", title: "Read replies aloud automatically",
                              detail: "The saved read-aloud preference is not a Boolean.", tone: .failed))
        } else {
            rows.append(trustFaceToggle("chat.read_replies_aloud", "Read replies aloud automatically",
                UserDefaults.standard.bool(forKey: "voiceAutoRead"), VoicePreference.quiet()
                    ? "Quiet mode is on. Ask me to turn it off to hear replies."
                    : "Ask me to turn on Quiet mode to silence speech here and on your phone after sync."))
        }
        return .init(id: "chat", rows: rows)
    }

    private func trustAgentsFace() async throws -> PartFace.Section {
        if await MainActor.run(body: { !contacts.loaded || contacts.loadError != nil }) { _ = try await contacts.refresh() }
        let state = await MainActor.run { (error: contacts.loadError, doors: contacts.doors) }
        if let error = state.error { throw PartCallError(code: "contacts_unavailable", message: error) }
        let rows = state.doors.compactMap { row -> PartFace.Row? in
            guard let peer = row.contact else { return nil }
            let failure = row.elevationFailure.map { "Your grant cannot take effect: " + $0.localizedDescription }
            return .init(id: "trust.agent_elevation_" + peer.id, title: row.displayName, detail: failure ?? row.about,
                tone: peer.elevationAllowed && failure != nil ? .attention : nil,
                control: !peer.elevationAllowed && failure != nil ? nil
                    : .toggle(peer.elevationAllowed, confirm: peer.elevationAllowed ? nil : "Let this agent use your existing permissions?",
                              call: settingSetCall("trust.agent_elevation_" + peer.id)))
        }.sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }
        return .init(id: "peers", footer: rows.isEmpty ? nil
            : "On, an agent may use the permissions you gave me. Only requests authenticated with its own connection's key use your grant.",
            rows: rows.isEmpty ? [.init(id: "peers.none", title: "No agents are connected", tone: .quiet, open: "page:connectors")] : rows)
    }

    private func trustAppsFace() async throws -> PartFace.Section {
        let snapshot = try await MacIntegrationPermissionStore(dataRoot: dataRoot).snapshotChecked()
        let readings = await trustGrantedReadings()
        var rows: [PartFace.Row] = []
        for id in MacIntegrationID.all {
            let name = MacIntegrationID.displayName(for: id)
            let modes = [MacIntegrationPermissionMode.read, .write].compactMap { mode -> PartFace.Row? in
                guard mode == .read ? MacIntegrationID.supportsRead(id) : MacIntegrationID.supportsWrite(id) else { return nil }
                let word = mode.rawValue.capitalized
                return trustFaceToggle("integration." + id + "." + mode.rawValue, word, snapshot.allows(id, mode: mode),
                    setting: "trust.mac_integration_" + id + "_" + mode.rawValue, named: name + " · " + word)
            }
            let read = MacIntegrationID.supportsRead(id) && snapshot.allows(id, mode: .read)
            let write = snapshot.allows(id, mode: .write)
            let held = read || write ? await Self.withheld(id, reading: read, writing: write) : nil
            rows.append(.init(id: "integration." + id, title: name, detail: held?.words ?? readings[id], open: held.map { "page:trust/" + $0.row }, rows: modes, inline: true))
        }
        return .init(id: "integrations", footer: "Checked before each use. Off fences Full Mac too.", rows: rows)
    }

    private static func withheld(_ id: String, reading: Bool, writing: Bool) async -> (words: String, row: String)? {
        var targets = [id]
        if id == MacIntegrationID.messages {
            targets = reading ? [id] : []
            if writing, let bundle = MacIntegrationID.appBundleIDs(for: id).first { targets.append("applescript:" + bundle) }
        }
        for (target, grant) in await SystemPermissionPreflight.cardReadings(targets, mode: reading ? .read : .write) {
            guard let sense = SystemPermissionSense.named(target) else { continue }
            let row = "grant." + (sense.capability == .automation ? "automation." + sense.name.lowercased() : sense.capability.rawValue)
            switch grant.status {
            case .denied, .restricted: return ("I need macOS to allow " + sense.capability.displayName + ".", row)
            case .notDetermined: return ("I haven't asked macOS for access yet.", row)
            case .granted where grant.needsRestart: return ("I can use this after one restart.", row)
            case .granted, .unknown: continue
            }
        }
        return nil
    }
}

func trustFaceToggle(_ id: String, _ title: String, _ on: Bool, _ detail: String? = nil, safe: Bool = false, setting: String? = nil,
                     named: String? = nil, asks: String? = nil) -> PartFace.Row {
    .init(id: id, title: title, detail: detail, control: .toggle(on,
        confirm: on == safe ? asks ?? "Change what I may do: " + (named ?? title) + "?" : nil, call: settingSetCall(setting ?? id)))
}
