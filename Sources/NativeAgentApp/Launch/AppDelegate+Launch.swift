import MacNerves
import BodyRuntime
import Foundation
import AppKit
import UserNotifications
import AppIntents
import NativeAgentCore
import SenseCore
import MindCore
import DeskCore
import PersistenceCore
import OSLog
import Synchronization
import NativeAgentShared
// Blueprint: | `AppDelegate+Launch.swift` | `AppDelegate`: Launch, the Services provider among it, turn-safe quit that tells the window whether the user quit or this app is being replaced, ingress retirement and shared sleep settlement |

extension AppDelegate {
    @MainActor private static var launchTask: Task<Void, Never>?
    @MainActor private static var bridgeLaunchWork: DispatchWorkItem?
    nonisolated private static let launchStopping = Atomic(false)
    @MainActor private static var launchDidStart = false

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.launchDidStart else { return }
        Self.launchDidStart = true
        _ = MacBodyNerve.lastWorkApp
        UNUserNotificationCenter.current().delegate = self
        NativeAgentEngine.installActionLabelsAtLaunch()
        NativeAgentNotificationActions.register()
        AskService.register()
        Self.launchTask = Task {
            defer { Self.launchTask = nil }
            await finishLaunching()
        }
    }

    @MainActor
    private func finishLaunching() async {
        do { try await ApplicationLifetime.shared.prepare() }
        catch {
            guard !Task.isCancelled else { return }
            Self.quitFromRunLoop()
            return
        }
        guard !Task.isCancelled else { return }
        do { try PersistenceCore.makeConversationFolders(dataRoot: PersistenceCore.defaultDataRoot()) }
        catch { ModuleLog.app("[launch] conversation folders could not be made: %@", error.localizedDescription) }
        NativeAgentShortcuts.updateAppShortcutParameters()
        approvalNotificationTask = Task { await NativeAgentApprovalNotifications.observe() }
        await AppRelaunch.shared.configure(
            scheduleTerminate: {
                DispatchQueue.main.async {
                    ModuleLog.app("[restart_app] settlement wait ended — terminating for relaunch")
                    AppDelegate.terminateFromRunLoop()
                }
            },
            spawnRelauncher: { _ = try AppRelaunch.spawnDetached(argv: $0) }
        )
        guard !Task.isCancelled else { return }
        Task.detached(priority: .utility) { ChromeExtensionFolder.refreshIfPresent() }
        guard !Task.isCancelled else { return }
        await NativeAgentEngine.reconcileConnectorCredentialsAtLaunch(dataRoot: PersistenceCore.defaultDataRoot())
        guard !Task.isCancelled else { return }

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(contextFlowWillSleep(_:)),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(contextFlowDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        MacSleep.shared.watch { _ = await NativeAgentEngine.liveDeviceSync.bridge.sayGoodbye(.asleep)?.value }
        await NativeAgentEngine.startContextFlowAtLaunch(dataRoot: PersistenceCore.defaultDataRoot())
        guard !Task.isCancelled else { return }

        NSApp.setActivationPolicy(.accessory)

        NativeAgentEngine.reconcileSpeechPermissionAtLaunch(dataRoot: PersistenceCore.defaultDataRoot())

        ApplicationLifetime.shared.applicationDidFinishLaunching()
        NativeAgentEngine.startResidentWorkAtLaunch(
            dataRoot: PersistenceCore.defaultDataRoot(),
            embeddingDescriptorURL: Bundle.main.url(forResource: "embedding-download", withExtension: "json"),
            storageUnavailable: {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = "Memory did not open"
                alert.informativeText = """
                    NativeAgent is running without memory this session: nothing is recalled or saved. Doctor shows the details under Live \
                    memory store.
                    """
                alert.addButton(withTitle: "OK")
                Task { _ = try? await FaceNativePanel.confirm(alert, activate: true) }
            },
            resumeMacTurn: { checkpoint, runtime in
                guard let model = await ApplicationLifetime.shared.appModel else { throw MacChatTurnLifecycleStoreError.invalidRecord }
                try await model.resumeMacChatTurn(checkpoint) { turn in
                    try await runtime.resumeTurn(checkpoint, turn: turn)
                }
            },
            approvals: .app())

        NativeAgentEngine.live.activityWatch.startAtLaunch()

        BrowserWindowController.shared.startIPCServer()
        ModuleLog.app("[claude-bootstrap] dispatching ClaudeBridge.startServer on dispatch queue")
        let bridgeWork = DispatchWorkItem(block: Self.startBridgesAtLaunch)
        Self.bridgeLaunchWork = bridgeWork
        DispatchQueue.global(qos: .userInitiated).async(execute: bridgeWork)
        let forwarder = ICloudIncomingTurnForwarder(sync: NativeAgentEngine.liveDeviceSync, port: EngineICloudIncomingTurnPort(
            engine: .live, client: { AppDelegate.residentIOSChatClient },
            presentation: {
                guard let appModel = ApplicationLifetime.shared.appModel else {
                    throw NSError(domain: "NativeAgentControlHandoff", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Mac chat is not attached"])
                }
                return appModel
            }))
        NativeAgentEngine.startDeviceSyncAtLaunch { await forwarder.forwardToSwiftRuntime($0, route: $1) }
        ModuleLog.app("[launch] body ready, resident startup dispatched")
    }

    nonisolated private static func startBridgesAtLaunch() {
        guard !launchStopping.load(ordering: .acquiring) else { return }
        ClaudeBridgeRuntime.shared.startSyncForBootstrap()
        if launchStopping.load(ordering: .acquiring) {
            ClaudeBridgeRuntime.shared.stop()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    @MainActor
    func application(
        _ application: NSApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task {
            do { try await ApplicationLifetime.shared.prepare() } catch { return }
            NativeAgentEngine.liveDeviceSync.bridge.cloudKitPushRegistrationSucceeded()
        }
    }

    @MainActor
    func application(
        _ application: NSApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Task {
            do { try await ApplicationLifetime.shared.prepare() } catch { return }
            await NativeAgentEngine.liveDeviceSync.bridge.cloudKitPushRegistrationFailed(error)
        }
    }

    @MainActor
    func application(
        _ application: NSApplication,
        didReceiveRemoteNotification userInfo: [String: Any]
    ) {
        let payload = Dictionary(uniqueKeysWithValues: userInfo.map {
            (AnyHashable($0.key), $0.value)
        })
        Task { @MainActor in
            do { try await ApplicationLifetime.shared.prepare() } catch { return }
            guard NativeAgentEngine.liveDeviceSync.bridge.recognizesCloudKitRemoteNotification(payload) else { return }
            await NativeAgentEngine.liveDeviceSync.bridge.handleCloudKitPushWake(payload)
        }
    }

    @MainActor static var quitWaitingForTurns = false

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Self.quitWaitingForTurns { return .terminateLater }
        Self.quitWaitingForTurns = true
        RootHold.leave()
        let lifetime = ApplicationLifetime.shared
        lifetime.stopPreparation()
        ChatCancelFlag.interruptForRestart()
        let leaving = Self.leavingAsked ?? (Self.installerWaits ? .replaced : .quit)
        let goodbye = lifetime.appModel == nil ? nil
            : NativeAgentEngine.liveDeviceSync.bridge.sayGoodbye(leaving == .replaced ? .restarting : .closed)
        closeQuitIngress()
        let browserDrain = BrowserWindowController.shared.stopIPCServer()
        let faceClose = Task { await Self.closeFaceProcess(leaving) }
        if lifetime.appModel != nil {
            settleQuit(after: faceClose, browserDrain: browserDrain, goodbye: goodbye)
        } else {
            Task { @MainActor in
                await faceClose.value
                await lifetime.joinPreparation()
                if lifetime.appModel != nil {
                    closeQuitIngress()
                    settleQuit(after: faceClose, browserDrain: browserDrain, goodbye: nil)
                } else {
                    await browserDrain.value
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
        return .terminateLater
    }

    @MainActor
    private func settleQuit(after faceClose: Task<Void, Never>, browserDrain: Task<Void, Never>, goodbye: Task<Void, Never>?) {
        let producerDrain = NativeAgentEngine.beginQuitProducerSettlement(appLaunch: Self.launchTask,
            appObservers: [approvalNotificationTask].compactMap { $0 })
        let settlement = NativeAgentEngine.beginQuitSleep(after: producerDrain, browserDrain: browserDrain)
        Task.detached {
            await NativeAgentEngine.quitDrained("Face window") { await faceClose.value }
            let slept = await NativeAgentEngine.sleepMind(after: settlement)
            ModuleLog.app("[quit] the agent's sleep: %@", slept)
            if await NativeAgentEngine.retireResidentWork(after: settlement, shutdownSenses: { await SensesAssembly.shutdown() }) {
                ModuleLog.app("[quit] resident work retired")
            }
            await NativeAgentEngine.quitDrained("the goodbye to the phone") { await goodbye?.value }
            do { try MacPersonInput.remember() } catch { ModuleLog.app("[quit] the user's last input not remembered: %@", error.localizedDescription) }
            let main = CFRunLoopGetMain()
            CFRunLoopPerformBlock(main, CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { NSApp.reply(toApplicationShouldTerminate: true) }
            }
            CFRunLoopWakeUp(main)
        }
    }

    @MainActor
    private func closeQuitIngress() {
        Self.launchTask?.cancel()
        Self.launchStopping.store(true, ordering: .releasing)
        Self.bridgeLaunchWork?.cancel()
        NativeAgentEngine.stopLaunchWork()
        approvalNotificationTask?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        guard ApplicationLifetime.shared.appModel != nil else { return }
        ClaudeBridgeRuntime.shared.stop()
        NativeAgentEngine.liveDeviceSync.bridge.tearDown()
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        closeQuitIngress()
    }

    @MainActor @objc private func contextFlowWillSleep(_ notification: Notification) {
        NativeAgentEngine.prepareContextForSleep()
    }

    @MainActor @objc private func contextFlowDidWake(_ notification: Notification) {
        NativeAgentEngine.reconcileContextAfterWake()
    }

}
