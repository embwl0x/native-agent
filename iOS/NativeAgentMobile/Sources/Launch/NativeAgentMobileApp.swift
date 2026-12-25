import Foundation
import SwiftUI
import AppIntents
import UserNotifications
import UIKit
import ActivityKit
import NativeAgentShared
import CloudKit
// Blueprint: | `NativeAgentMobileApp.swift` | App scene, service bootstrap and process launch hooks |

@main
struct NativeAgentMobileApp: App {
    @UIApplicationDelegateAdaptor(NativeAgentMobilePushDelegate.self) private var pushDelegate
    @State private var pairingStore: PairingStore
    @State private var bridgeClient: PairedMacClient
    @State private var chatStore = ChatStore.shared
    @State private var voiceOutput = VoiceLine.shared.output
    private let notificationDelegate = NativeAgentNotificationDelegate()
    @State private var didApplyPairingSecretLaunchArgument = false
    @State private var didScheduleTestNotificationLaunchArgument = false
    @AppStorage("NativeAgentMobile.pairingSkipped") private var pairingSkipped = false
    @AppStorage(NativeAgentAppearance.storageKey) private var appearanceRawValue = NativeAgentAppearance.system.rawValue

    init() {
        PhoneLaunch.began()
        let line = VoiceLine.shared
        VoicePress.perform = { await line.pressFromOutside($0) }
        VoiceEnd.perform = { line.endFromOutside(line: $0, take: $1, operation: $2) }
        ChatRuntimeControls.primeDeviceSourceKey()
        MobileNotificationRouting.register()
        NativeAgentMobileShortcuts.updateAppShortcutParameters()
        let pairing = PairingStore()
        _pairingStore = State(initialValue: pairing)
        iCloudBridge.shared.pairingStore = pairing
        iCloudSyncEngine.shared.pairingStore = pairing
        let client = PairedMacClient()
        client.pairingStore = pairing
        _bridgeClient = State(initialValue: client)
        line.client = client
        UNUserNotificationCenter.current().delegate = notificationDelegate
        if pairing.usesICloudTransport { iCloudBridge.shared.setup() }
        PhonePlaces.shared.resume()
        PhoneGlanceFacts.shared.follow()
        VoiceActivity.endLeftOver()
    }

    private var shouldShowMainApp: Bool {
        pairingStore.isPaired || pairingSkipped || pairingStore.connectionRepairPending
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var foregroundRefreshTask: Task<Void, Never>?
    @State private var foregroundRefreshID: UUID?
    @State private var foregroundRefreshPairing: Data?

    private func refreshOnForeground() {
        PhoneTurnActivity.shared.resume()
        guard pairingStore.usesICloudTransport else { return }
        let pairing = pairingStore.iCloudPairingSecret
        guard foregroundRefreshTask == nil || foregroundRefreshPairing != pairing else { return }
        foregroundRefreshTask?.cancel()
        let generation = UUID()
        foregroundRefreshID = generation
        foregroundRefreshPairing = pairing
        bridgeClient.isConnecting = true
        bridgeClient.refreshConnection()
        PhonePlaces.shared.resume()
        foregroundRefreshTask = Task { @MainActor in
            defer {
                if foregroundRefreshID == generation {
                    bridgeClient.isConnecting = false
                    bridgeClient.refreshConnection()
                    foregroundRefreshTask = nil
                }
            }
            await iCloudBridge.shared.deviceIncomingSetupTask?.value
            guard !Task.isCancelled, pairing == pairingStore.iCloudPairingSecret else { return }
            let sync = iCloudSyncEngine.shared
            await sync.refreshLightweightSnapshots()
            guard !Task.isCancelled, pairing == pairingStore.iCloudPairingSecret else { return }
            await chatStore.sendWhatWasShared()
            guard !Task.isCancelled, pairing == pairingStore.iCloudPairingSecret else { return }
            let group = sync.foregroundSnapshotGroup
            await sync.refreshSnapshotGroup(group)
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if shouldShowMainApp {
                    ContentView()
                        .environment(pairingStore)
                        .environment(bridgeClient)
                        .environment(chatStore)
                        .environment(voiceOutput)
                        .onAppear {
                            bridgeClient.onNetworkPathRestored = { [weak chatStore = chatStore] in
                                chatStore?.outgoingCauseEnded(.path)
                                Task { await chatStore?.sendWhatWasShared() }
                                Task { await iCloudBridge.shared.registerFailedPush() }
                                PhoneTurnActivity.shared.resume()
                            }
                            iCloudBridge.shared.onTransportSucceeded = { [weak chatStore = chatStore] in
                                chatStore?.outgoingCauseEnded(.contact)
                                PhoneDestinations.shared.contactSucceeded()
                            }
                            iCloudBridge.shared.onAccountRecovered = {
                                Task { await iCloudBridge.shared.registerFailedPush() }
                            }
                            configureNotifications()
                            configureTransport()
                            checkLaunchArgsForTestSend()
                            checkLaunchArgsForTestNotification()
                            checkLaunchArgsForPairingSecret()
                            checkLaunchArgsForSnapshotFixture()
                            refreshOnForeground()
                        }
                        .onChange(of: pairingStore.isICloudPaired) { _, _ in
                            configureTransport()
                            configureNotifications()
                            refreshOnForeground()
                        }
                        .onChange(of: pairingStore.iCloudPairingSecret) { _, _ in
                            configureTransport()
                            configureNotifications()
                            refreshOnForeground()
                        }
                        .onChange(of: scenePhase) { _, newPhase in
                            if newPhase == .background {
                                voiceOutput.stop()
                                VoiceNoteBubble.stopPlayback()
                            }
                            if newPhase != .active {
                                Task { await chatStore.saveChat() }
                            }
                            if newPhase == .active { refreshOnForeground() }
                        }
                } else {
                    PairingView(onSkip: {
                        pairingSkipped = true
                        configureTransport()
                    }, onPaired: {
                        pairingSkipped = false
                        configureTransport()
                        configureNotifications()
                    })
                    .environment(pairingStore)
                    .onAppear {
                        iCloudSyncEngine.shared.pairingStore = pairingStore
                        iCloudBridge.shared.pairingStore = pairingStore
                        checkLaunchArgsForPairingSecret()
                    }
                }
            }
            .onOpenURL { url in
                if let destination = PhoneDestination(link: url) { PhoneDestinations.shared.open(destination) }
            }
            .task { announcePhoneToMac() }
            .onChange(of: pairingStore.iCloudPairingSecret) { _, _ in announcePhoneToMac() }
            .preferredColorScheme(NativeAgentAppearance.resolved(appearanceRawValue).colorScheme)
        }
        .commands { PhoneCommands() }
    }

    private func announcePhoneToMac() {
        guard shouldShowMainApp, let secret = pairingStore.iCloudPairingSecret, pairingStore.request == .closed,
              !pairingStore.connectionRepairPending, !pairingStore.isRepairingConnection else { return }
        iCloudSyncEngine.shared.pairingStore = pairingStore
        Task {
            guard secret == pairingStore.iCloudPairingSecret, pairingStore.request == .closed,
                  !pairingStore.connectionRepairPending, !pairingStore.isRepairingConnection else { return }
            do {
                _ = try await iCloudSyncEngine.shared.sendAction(.make(action: "pairDevice", payload: [:]),
                                                                 intentionalNewRequest: true, showUnconfirmedNotice: false)
            } catch {
                guard secret == pairingStore.iCloudPairingSecret, pairingStore.request == .closed else { return }
                let notice = PhoneNoticeCauses.shared.noted("I couldn’t confirm your Mac heard from this iPhone.",
                                                            cause: "Phone announcement: \(error.localizedDescription)")
                let stop = OutgoingStop(error)
                let covered = stop.cause == .conversation || (bridgeClient.interruption != nil && (stop.isCloudBlock || stop.cause == .connection))
                if !pairingStore.isPaired || !covered { iCloudSyncEngine.shared.syncError = notice }
            }
        }
    }

    private func configureNotifications() {
        UNUserNotificationCenter.current().delegate = notificationDelegate
        iCloudSyncEngine.shared.pairingStore = pairingStore

        guard pairingStore.usesICloudTransport else {
            NSLog("[NativeAgentMobile] notification registration deferred until iCloud pairing")
            return
        }

        Task {
            switch await Self.notificationPermission() {
            case .authorized, .provisional, .ephemeral:
                NSLog("[NativeAgentMobile] notification authorization granted=true")
                UIApplication.shared.registerForRemoteNotifications()
            case .notDetermined:
                await PhoneAsk.notifications.say()
                let granted: Bool
                do { granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) }
                catch {
                    granted = false
                    NSLog("[NativeAgentMobile] notification authorization error: %@", error.localizedDescription)
                }
                NSLog("[NativeAgentMobile] notification authorization granted=%@", granted ? "true" : "false")
                await PhoneAlerts.shared.readPermission()
                if granted { UIApplication.shared.registerForRemoteNotifications() }
            case .denied:
                NSLog("[NativeAgentMobile] notification authorization granted=false")
            @unknown default:
                NSLog("[NativeAgentMobile] notification authorization status unknown")
            }
        }
    }

    private nonisolated static func notificationPermission() async -> UNAuthorizationStatus {
        await withCheckedContinuation { answer in
            UNUserNotificationCenter.current().getNotificationSettings { answer.resume(returning: $0.authorizationStatus) }
        }
    }

    private func configureTransport() {
        guard !pairingStore.isRepairingConnection else { return }
        iCloudSyncEngine.shared.pairingStore = pairingStore
        iCloudBridge.shared.pairingStore = pairingStore
        bridgeClient.pairingStore = pairingStore
        PhonePlaces.shared.resume()
        PhoneTurnActivity.shared.resume()
        if pairingStore.usesICloudTransport {
            bridgeClient.configureICloud()
        } else if pairingStore.connectionRepairPending {
            iCloudBridge.shared.setup()
        } else {
            bridgeClient.disconnect()
        }
    }

    private func checkLaunchArgsForTestSend() {
        NativeAgentDeepLinkSendHook.stageLaunchArguments(ProcessInfo.processInfo.arguments)
    }

    private func checkLaunchArgsForPairingSecret() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-pairingSecretBase64"), !didApplyPairingSecretLaunchArgument else { return }
        didApplyPairingSecretLaunchArgument = true
        guard let data = NativeAgentLaunchArgumentPresentation.pairingSecret(from: args) else {
            NSLog("[NativeAgentMobile] -pairingSecretBase64: invalid (need 32 bytes base64)")
            return
        }
        Task { @MainActor in
            guard pairingStore.applyCloudKitPairingSecret(data) else { return }
            do {
                try pairingStore.applyICloudPairing(acceptance: nil, secret: data, answersThisRequest: true)
                NSLog("[NativeAgentMobile] -pairingSecretBase64: installed through PairingStore; isICloudPaired=true")
            } catch {
                NSLog("[NativeAgentMobile] -pairingSecretBase64: confirmation could not be saved: %@", error.localizedDescription)
            }
        }
        #endif
    }

    private func checkLaunchArgsForSnapshotFixture() {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-snapshotFixture") else { return }
        Task { @MainActor in
            let sync = iCloudSyncEngine.shared
            sync.snapshotDir = URL.documentsDirectory.appendingPathComponent("fixture", isDirectory: true)
            await sync.refreshSnapshotGroup(.core)
            if let fixture = sync.snapshotDir { sync.faces.showKept(in: fixture.appendingPathComponent("faces.json")) }
            await sync.faces.settled()
            NSLog("[NativeAgentMobile] -snapshotFixture: read the saved pages")
        }
        #endif
    }

    private func checkLaunchArgsForTestNotification() {
        let args = ProcessInfo.processInfo.arguments
        guard !didScheduleTestNotificationLaunchArgument,
              args.contains("-sendTestNotification")
        else { return }
        didScheduleTestNotificationLaunchArgument = true
        let name = iCloudSyncEngine.shared.agentDisplayName
        Task.detached {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            NSLog("[NativeAgentMobile] launch test notification authorization granted=%@", granted ? "true" : "false")
            let settings = await center.notificationSettings()
            NSLog("[NativeAgentMobile] launch test notification settings authorization=%ld alert=%ld", settings.authorizationStatus.rawValue,
                settings.alertSetting.rawValue)
            guard granted || settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

            let content = MobileNotificationRouting.plain("launch_test", name: name)
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
            let request = UNNotificationRequest(
                identifier: "nativeagent.launch-test.\(UUID().uuidString)",
                content: content,
                trigger: trigger
            )
            do {
                try await center.add(request)
                NSLog("[NativeAgentMobile] launch test notification scheduled")
            } catch {
                NSLog("[NativeAgentMobile] launch test notification add failed: %@", error.localizedDescription)
            }
        }
    }

}
