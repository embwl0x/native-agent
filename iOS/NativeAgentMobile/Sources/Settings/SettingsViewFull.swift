import Observation
import SwiftUI
import Foundation
import CryptoKit
import UIKit
import NativeAgentShared
// Blueprint: | `SettingsViewFull.swift` | Device settings, appearance and release version; shared refresh/availability; push diagnostics in Status; a phone setting whose write throws while its readback still shows the earlier value is answered as a refusal, said once |

enum SettingsMacHealthPresentation {
    static func versionText(_ version: String) -> String {
        version.components(separatedBy: "-dev.").first ?? version
    }

    static func healthText(_ doctorStatus: String?) -> String {
        switch doctorStatus {
        case "ok": "OK"
        case "warn": "Needs a look"
        case "fail": "Needs fixing"
        case "unread": "Part of it couldn't be read"
        case "unavailable": "Unavailable"
        case nil, "unmeasured": "Not checked yet"
        default: "Unrecognized verdict"
        }
    }

    static func uptimeText(_ launchedAt: Date, now: Date = Date()) -> String {
        let formatted = UserDisplayFormatters.humanizeDuration(max(0, now.timeIntervalSince(launchedAt)))
        return formatted.isEmpty ? "Unknown" : formatted
    }
}

enum SettingsLegalLinksPresentation {
    static func destination(for rawValue: String?) -> URL? {
        guard let rawValue,
              let url = URL(string: rawValue),
              url.scheme?.lowercased() == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    static func unavailableText(for label: String) -> String {
        "\(label) link is unavailable in this build."
    }
}

struct SettingsViewFull: View {
    enum Presentation { case page, sheet }

    var presentation = Presentation.page
    var opensConnection = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.faceRouter) private var router
    @Environment(PairingStore.self) private var pairingStore
    @Environment(PairedMacClient.self) private var bridgeClient
    @State private var store = SettingsStore()
    @State private var phoneCode: String?
    @State private var showRePairSheet = false
    @State private var pushedFace: MobileFaceDestination?
    private var session: FacePageSession { store.sync.pageSessions.page("phone-settings") }
    private var localControls: [PhoneLocalSetting] {
        [NativeAgentAppearance.settingControl, HazeColor.settingControl]
    }

    var body: some View {
        ScrollViewReader { proxy in
            AlivePage(title: "Settings", line: "This \(PhoneDevice.name), its link to the Mac, and the Mac's own settings.") {
                FaceView(face: appearanceFace, door: localDoor, session: session)
                Section("Connection") { MacStatusDetail().aliveListRow().id("connection") }
                FaceView(face: connectionFace, door: localDoor, session: session)
                MobileFaceRows(page: "settings") { pushedFace = $0 }
                PhonePlacesSettings()
                PhoneSensesSettings()
                FaceView(face: aboutFace, door: localDoor, session: session)
            }
            .navigationDestination(item: $pushedFace) { $0.view }
            .toolbar {
                if presentation == .sheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .onAppear { if opensConnection { proxy.scrollTo("connection", anchor: .top) } }
        }
        .task(id: pairingStore.iCloudPairingSecret) {
            phoneCode = nil
            guard pairingStore.isICloudSigned, let key = try? await PhoneSigningIdentity.shared.key(), !Task.isCancelled else { return }
            phoneCode = NAPairingConfirmation.code(for: DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation))
        }
        .task {
            await PhoneAlerts.shared.readPermission()
            await store.refresh()
        }
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await PhoneAlerts.shared.readPermission() } } }
        .refreshable { await store.refresh() }
        .fullScreenCover(isPresented: $showRePairSheet) {
            PairingView(onSkip: { showRePairSheet = false }, onPaired: {
                showRePairSheet = false
                UserDefaults.standard.set(false, forKey: "NativeAgentMobile.pairingSkipped")
                iCloudSyncEngine.shared.pairingStore = pairingStore
                iCloudBridge.shared.pairingStore = pairingStore
                if pairingStore.usesICloudTransport { bridgeClient.configureICloud() }
                else { bridgeClient.disconnect() }
            }, showsSystemToasts: true)
            .environment(pairingStore)
        }
    }

    private var appearanceFace: PartFace {
        let rows = localControls.map { control -> PartFace.Row in
            let row = control.row()
            let drawn: PartFace.Control?
            if let value = row.value {
                if control.type == "boolean" { drawn = .init(on: value == "true", call: .init("phone.setting", ["id": .string(control.id)])) }
                else {
                    drawn = .init(options: control.choices.map { .init(id: $0, label: $0.capitalized) }, selected: value,
                        call: .init("phone.setting", ["id": .string(control.id)]))
                }
            } else { drawn = nil }
            return .init(id: control.id, title: control.label, detail: row.unavailableReason, control: drawn)
        }
        return .init(sections: [
            .init(id: "appearance", title: "Appearance", footer: "System follows this \(PhoneDevice.name)'s appearance. Haze is the light behind every screen.",
                rows: rows)
        ])
    }

    private var connectionFace: PartFace {
        var healthRows: [PartFace.Row] = []
        if let health = store.sync.health {
            healthRows = [.init(id: "state", title: "Mac health", detail: health.doctorIssue,
                    value: SettingsMacHealthPresentation.healthText(health.doctorStatus)),
                .init(id: "app", title: "App", value: health.app),
                .init(id: "version", title: "Version", value: SettingsMacHealthPresentation.versionText(health.version)),
                .init(id: "uptime", title: "Uptime", value: SettingsMacHealthPresentation.uptimeText(health.launchedAt))]
            if !store.sync.availableSettingsFields.contains(.health) {
                healthRows.append(.init(id: "health-read", title: "The latest health snapshot could not be read.", detail: "Showing the last known report."))
            }
        } else { healthRows = [.init(id: "waiting", title: store.isLoading ? "Loading health snapshot…" : "No health report has reached this \(PhoneDevice.name).")] }
        let rows: [PartFace.Row] = [.init(id: "refresh", title: "Connection", detail: phoneCode.map { "This \(PhoneDevice.name)’s code is " + $0 }, actions: [.init(id: "check", label: "Refresh connection",
            call: .init("phone.connection.refresh"))]),
            .init(id: "pair", title: pairingStore.isICloudSigned ? NAPairingConfirmation.purpose : "Set up Mac connection", actions: [
                .init(id: "pair", label: "Pair with Mac", call: .init("phone.connection.pair"))]),
            .init(id: "repair", title: "Connection repair", actions: [.init(id: "repair", label: "Repair connection",
                call: .init("phone.connection.repair"), unavailable: pairingStore.isRepairingConnection ? "Repair is already running." : nil)])]
        var sections: [PartFace.Section] = [.init(id: "connection", rows: rows),
            .init(id: "mac", title: "Mac", rows: healthRows),
            PhoneAlerts.shared.section,
        ]
        sections.append(.init(id: "on-mac", title: "On your Mac", rows: [
            .init(id: "trust", title: "Trust", detail: "What I may do on my own", open: "page:trust"),
            .init(id: "connectors", title: "Connectors", detail: "Telegram and the other services I can reach", open: "page:connectors"),
            .init(id: "providers", title: "Providers", detail: "The models I think with", open: "page:providers")
        ]))
        sections.append(.init(id: "tools", title: "How I work", rows: PhoneTool.allCases.map { tool in
            PartFace.Row(id: "tool-" + tool.rawValue, title: tool.title, open: "page:" + PhoneReach.localPage + "/" + tool.rawValue)
        }))
        return .init(sections: sections)
    }

    private var aboutFace: PartFace {
        var rows = [("Privacy Policy", "NativeAgentPrivacyPolicyURL"), ("Support", "NativeAgentSupportURL")].map { title, key in
            if let url = SettingsLegalLinksPresentation.destination(for: Bundle.main.object(forInfoDictionaryKey: key) as? String) {
                return PartFace.Row(id: key, title: title, open: "url:" + url.absoluteString)
            }
            return PartFace.Row(id: key, title: title, detail: SettingsLegalLinksPresentation.unavailableText(for: title))
        }
        rows.append(.init(id: "phone-version", title: "Version", value: SettingsMacHealthPresentation.versionText(
            Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")))
        return .init(sections: [.init(id: "about", title: "About", rows: rows)])
    }

    private var localDoor: ClosureFaceDoor {
        ClosureFaceDoor(open: { link in
            router.open(link) { pushedFace = $0 }
        }, waitingOn: "this \(PhoneDevice.name)'s settings or the Mac connection") { submission in
            do {
                if submission.expectedCall.action == "phone.setting" {
                    guard let id = submission.expectedCall.args["id"]?.stringValue,
                          let control = localControls.first(where: { $0.id == id }), let write = control.write else {
                        throw PhoneLocalSetting.refusal("Read this \(PhoneDevice.name) setting before changing it.")
                    }
                    if !submission.checking {
                        let before = try control.read()
                        do {
                            guard let value = submission.value else { throw PhoneLocalSetting.failure("The setting needs its new value.") }
                            if control.type == "boolean" {
                                guard ["on", "off"].contains(value) else { throw PhoneLocalSetting.failure("The switch takes on or off.") }
                                let wanted = value == "on" ? "true" : "false"
                                if try control.read() != wanted { try await write(wanted, .person) }
                            } else if try control.read() != value { try await write(value, .person) }
                        } catch where (try? control.read()) == before {
                            let words: String
                            if case DeviceSyncError.underlying(message: let reason) = error { words = reason } else { words = error.localizedDescription }
                            return .init(failure: WireFailure(code: "phone_setting_refused", message: words,
                                                              cause: nil, effects: .none), effects: .none)
                        }
                    }
                    let saved = try control.read()
                    let readback = control.type == "boolean" ? (saved == "true" ? "on" : "off") : saved
                    return .init(effects: .known, accepted: true, committed: [.init(id: "value", value: .string(readback))])
                }
                if submission.checking { return .init(words: "Read Connection for the current evidence.", effects: .unknown) }
                switch submission.expectedCall.action {
                case "phone.connection.pair": showRePairSheet = true
                case "phone.connection.repair":
                    try await bridgeClient.repairConnection()
                    showRePairSheet = true
                case "phone.alerts.settings":
                    guard let url = URL(string: UIApplication.openNotificationSettingsURLString), await UIApplication.shared.open(url) else {
                        throw PhoneLocalSetting.refusal("I couldn’t open Settings. Go to Settings → Notifications → NativeAgent.")
                    }
                case "phone.connection.refresh":
                    iCloudBridge.shared.setup()
                    let pairing = await pairingStore.refreshFromCloudKit()
                    _ = await iCloudBridge.shared.pollIncomingNow()
                    let result = await store.refresh()
                    if case .failure(let error) = pairing.read {
                        let errors = [error.localizedDescription, result.feedbackMessage].compactMap { $0 }
                        throw SyncError.unsupported(errors.joined(separator: " "))
                    }
                    if let error = result.feedbackMessage { throw SyncError.unsupported(error) }
                    let words = pairing.materialChanged ? "I updated the pairing key." : "I checked the pairing key."
                    return .init(words: words, effects: .known, accepted: true)
                default: throw PhoneLocalSetting.refusal("This Settings action is unavailable.")
                }
                return .init(effects: .none, accepted: true)
            } catch { return .phoneFailure(error) }
        }
    }
}

@MainActor
@Observable
final class SettingsStore {
    let sync: iCloudSyncEngine
    var isLoading = false
    @ObservationIgnored private var refreshTask: Task<SettingsSnapshotRefreshOutcome, Never>?
    init(sync: iCloudSyncEngine = .shared) {
        self.sync = sync
    }

    @discardableResult
    func refresh() async -> SettingsSnapshotRefreshOutcome {
        if let refreshTask { return await refreshTask.value }
        isLoading = true
        let task = Task { @MainActor in await sync.refreshSettingsSnapshot() }
        refreshTask = task
        defer {
            refreshTask = nil
            isLoading = false
        }
        return await task.value
    }
}
