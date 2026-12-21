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
    @State private var voiceInput = VoiceInputController()
    @State private var voiceOutput = VoiceOutputController()
    private let notificationDelegate = NativeAgentNotificationDelegate()
    @State private var didApplyPairingSecretLaunchArgument = false
    @State private var didScheduleTestNotificationLaunchArgument = false
    @AppStorage("NativeAgentMobile.pairingSkipped") private var pairingSkipped = false
    @AppStorage(NativeAgentAppearance.storageKey) private var appearanceRawValue = NativeAgentAppearance.system.rawValue

    init() {
        PhoneTalkCommands.handle = { callID, command in
            let talk = TalkModeController.shared
            guard talk.acceptsCommand(callID: callID) else { return false }
            switch command {
            case .setMuted(let muted): talk.setMuted(muted)
            case .end: talk.end()
            }
            return true
        }
        Task { await TalkModeController.endTalkActivities(callID: nil) }
        ChatRuntimeControls.primeDeviceSourceKey()
        MobileNotificationRouting.register()
        NativeAgentMobileShortcuts.updateAppShortcutParameters()
        let pairing = PairingStore()
        _pairingStore = State(initialValue: pairing)
        iCloudBridge.shared.pairingStore = pairing
        iCloudSyncEngine.shared.pairingStore = pairing
        _bridgeClient = State(initialValue: PairedMacClient())
        UNUserNotificationCenter.current().delegate = notificationDelegate
        if pairing.usesICloudTransport { iCloudBridge.shared.setup() }
        PhonePlaces.shared.resume()
    }

    private var shouldShowMainApp: Bool {
        pairingStore.isPaired || pairingSkipped || pairingStore.connectionRepairPending
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var foregroundRefreshTask: Task<Void, Never>?
    @State private var foregroundRefreshID: UUID?
    @State private var foregroundRefreshPairing: Data?

    private func refreshOnForeground() {
        PhoneTurnActivity.shared.resumeWorkActivities()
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
                        .environment(voiceInput)
                        .environment(voiceOutput)
                        .onAppear {
                            bridgeClient.onNetworkPathRestored = { [weak chatStore = chatStore] in
                                chatStore?.recoverQueuedSendTransport()
                                PhoneTurnActivity.shared.resumeWorkActivities()
                            }
                            iCloudBridge.shared.onTransportSucceeded = { [weak chatStore = chatStore] in
                                chatStore?.recoverQueuedSendTransport()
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
                                Task {
                                    do { try await chatStore.storage.flush() }
                                    catch { chatStore.errorBanner = error.localizedDescription }
                                }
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
            .task { announcePhoneToMac() }
            .onChange(of: pairingStore.iCloudPairingSecret) { _, _ in announcePhoneToMac() }
            .preferredColorScheme(NativeAgentAppearance.resolved(appearanceRawValue).colorScheme)
        }
    }

    private func announcePhoneToMac() {
        guard pairingStore.iCloudPairingSecret != nil,
              !pairingStore.connectionRepairPending, !pairingStore.isRepairingConnection else { return }
        iCloudSyncEngine.shared.pairingStore = pairingStore
        Task {
            guard !pairingStore.connectionRepairPending, !pairingStore.isRepairingConnection else { return }
            do {
                _ = try await iCloudSyncEngine.shared.sendAction(.make(action: "pairDevice", payload: [:]), intentionalNewRequest: true)
            } catch {
                iCloudSyncEngine.shared.syncError = PhoneNoticeCauses.shared.noted(
                    "I couldn't confirm your Mac heard from this iPhone. Check Connectors → iPhone on your Mac.",
                    cause: "Phone announcement: \(error.localizedDescription)")
                iCloudBridge.shared.syncStatus = "Phone announcement: \(error.localizedDescription)"
                NSLog("[NativeAgentMobile] Phone announcement failed: %@", error.localizedDescription)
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

        let register: @Sendable () -> Void = {
            Task { @MainActor in
                UIApplication.shared.registerForRemoteNotifications()
            }
        }

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                NSLog("[NativeAgentMobile] notification authorization granted=true")
                register()
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, error in
                    if let error {
                        NSLog("[NativeAgentMobile] notification authorization error: %@", error.localizedDescription)
                    }
                    NSLog("[NativeAgentMobile] notification authorization granted=%@", granted ? "true" : "false")
                    guard granted else { return }
                    register()
                }
            case .denied:
                NSLog("[NativeAgentMobile] notification authorization granted=false")
            @unknown default:
                NSLog("[NativeAgentMobile] notification authorization status unknown")
            }
        }
    }

    private func configureTransport() {
        guard !pairingStore.isRepairingConnection else { return }
        iCloudSyncEngine.shared.pairingStore = pairingStore
        iCloudBridge.shared.pairingStore = pairingStore
        bridgeClient.pairingStore = pairingStore
        PhonePlaces.shared.resume()
        PhoneTurnActivity.shared.resumeWorkActivities()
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
                try pairingStore.applyICloudPairing(acceptance: nil, secret: data)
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
            for group in [NAMobileSnapshotGroup.core, .chat, .faces] { _ = await sync.refreshSnapshotGroup(group) }
            let main = sync.chatTranscripts.max { a, b in
                a.value.messages.filter { $0.role == .user }.count < b.value.messages.filter { $0.role == .user }.count
            }?.key
            ChatStore.shared.setSelectedSessionID(main)
            NSLog("[NativeAgentMobile] -snapshotFixture: read %d conversations, opened one of %d rows", sync.chatTranscripts.count,
                  main.flatMap { sync.chatTranscripts[$0]?.messages.count } ?? 0)
            guard ProcessInfo.processInfo.arguments.contains("-replayOldLive"), let main,
                  let saved = sync.chatTranscripts[main]?.records.first(where: { $0.role == "assistant" && $0.runId != nil && !$0.content.isEmpty }),
                  let savedRun = saved.runId
            else { return }
            let hourAgo = Date().addingTimeInterval(-3600)
            for run in [savedRun, "replayed-older-run"] {
                for seq in 1...12 {
                    let text = String(saved.content.prefix(saved.content.count * seq / 12))
                    await ChatStore.shared.receiveICloudReply(BridgeMessage.make(
                        id: "live-\(run)-\(seq)", sender: "mac", text: text, sessionID: main, correlationID: run,
                        metadata: ["live": "true", "kind": "text_delta", "seq": String(seq), "source": "mac"],
                        timestamp: hourAgo.addingTimeInterval(Double(seq))))
                }
            }
            NSLog("[NativeAgentMobile] -replayOldLive: replayed 24 old live deltas")
        }
        #endif
    }

    private func checkLaunchArgsForTestNotification() {
        let args = ProcessInfo.processInfo.arguments
        guard !didScheduleTestNotificationLaunchArgument,
              let notification = NativeAgentLaunchArgumentPresentation.testNotification(from: args)
        else { return }
        didScheduleTestNotificationLaunchArgument = true
        Task.detached {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            NSLog("[NativeAgentMobile] launch test notification authorization granted=%@", granted ? "true" : "false")
            let settings = await center.notificationSettings()
            NSLog("[NativeAgentMobile] launch test notification settings authorization=%ld alert=%ld", settings.authorizationStatus.rawValue,
                settings.alertSetting.rawValue)
            guard granted || settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }

            let content = UNMutableNotificationContent()
            content.title = notification.title
            content.body = notification.body
            content.sound = .default
            content.userInfo = ["screen": "activity", "source": "launch_test"]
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
