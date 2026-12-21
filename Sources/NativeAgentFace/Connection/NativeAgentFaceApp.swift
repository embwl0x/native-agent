import Dispatch
import Observation
import SwiftUI
import AppKit
import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `NativeAgentFaceApp.swift` | Copied window bootstrap; its only agent owner is the inherited pipe client; it ends with its body's process |

@main
struct NativeAgentFaceApp: App {
    @NSApplicationDelegateAdaptor(FaceAppDelegate.self) private var delegate
    @State private var session = FaceSession.shared
    @State private var appearance = AppearanceController.shared

    var body: some Scene {
        Window("NativeAgent", id: ApplicationLifetime.mainSceneID) {
            Group {
                switch session.client.state {
                case .connecting:
                    ShellLoadingState(text: "Connecting…")
                        .padding(NativeAgentSpacing.xl)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background { ShellSheet() }
                case .connected:
                    MainWindowContent()
                        .environment(session.model)
                        .environment(\.colorScheme, appearance.colorScheme)
                case .failed(let detail):
                    NativeEmptyState(title: "I couldn't connect", detail: detail,
                                     action: ShellStateAction(title: "Close") { NSApp.terminate(nil) })
                        .textSelection(.enabled)
                        .background { ShellSheet() }
                case .closed: NativeEmptyState(title: "My connection closed", detail: "").background { ShellSheet() }
                }
            }
            .frame(minWidth: 820, minHeight: 560)
            .background { MainWindowFrame() }
            .onChange(of: session.model.facePreference(AppearanceController.preferenceKey, as: Bool.self), initial: true) { _, dark in
                if let dark { appearance.setPreferDark(dark) }
            }
            .onChange(of: session.model.presentationHistory, initial: true) { _, reading in
                if let reading { PresentationOccurrence.received(reading, appModel: session.model) }
            }
            .onChange(of: session.client.state, initial: true) { _, state in
                if state == .connected { FaceReports.shared.connect(session.client) }
            }
        }
        .defaultSize(width: 1280, height: 860)
        .restorationBehavior(.disabled)
        .windowStyle(.hiddenTitleBar)
        .commands {
            ChatFocusedCommands()
            ShellViewCommands(appModel: session.model)
            FaceWindowCommands(appModel: session.model)
        }
    }
}

struct FaceWindowCommands: Commands {
    let appModel: AppModel
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        let _ = ApplicationLifetime.shared.configureMainWindowOpening { [openWindow] in openWindow(id: ApplicationLifetime.mainSceneID) }
        CommandGroup(replacing: .appTermination) {
            Button("Quit NativeAgent") {
                NSApp.terminate(nil)
            }.keyboardShortcut("q", modifiers: .command)
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsLink.open(.settings) }.keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button("New chat") {
                ApplicationLifetime.shared.request(.sidebar(.chat))
                Task { await appModel.newChatSession() }
            }.keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button("Check for updates…") {
                appModel.enqueueWindowAction(.updates)
            }
            Button("Refresh status") { appModel.manualRefreshRequest = UUID() }.keyboardShortcut("r", modifiers: .command)
        }
        CommandGroup(after: .windowList) {
            Button("Browser") {
                appModel.enqueueWindowAction(.browser)
            }.keyboardShortcut("b", modifiers: [.command, .option])
        }
        CommandMenu("Navigate") {
            Button("Command palette…") { NotificationCenter.default.post(OpenCommandPaletteRequest()) }
                .keyboardShortcut("k", modifiers: .command)
            if let layout = appModel.shellLayout {
                ForEach(NavigateMenuPresentation.entries(layout)) { entry in
                    Button(entry.title) { ApplicationLifetime.shared.request(.sidebar(entry.item)) }
                        .keyboardShortcut(entry.shortcut.map { KeyboardShortcut(KeyEquivalent($0), modifiers: .command) })
                }
            }
            Button("Knowledge graph") { ApplicationLifetime.shared.request(.sidebar(.knowledge)) }
            Button("Approvals") { ApplicationLifetime.shared.request(.activity(.approvals)) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Inbox") { ApplicationLifetime.shared.request(.activity(.inbox)) }
                .keyboardShortcut("i", modifiers: [.command, .shift])
        }
    }
}

@MainActor final class FaceAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private static var endingWithBody = false
    private var bodyExit: DispatchSourceProcess?

    static func endWithBody() {
        endingWithBody = true
        NSApp.terminate(nil)
    }

    private func followBody() {
        let body = getppid()
        guard body != 1 else { Self.endWithBody(); return }
        let watch = DispatchSource.makeProcessSource(identifier: body, eventMask: .exit, queue: .main)
        watch.setEventHandler { MainActor.assumeIsolated { FaceAppDelegate.endWithBody() } }
        watch.resume()
        bodyExit = watch
        if getppid() != body { Self.endWithBody() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"] != nil else {
            let bodyAppURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            NSWorkspace.shared.openApplication(at: bodyAppURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                Task { @MainActor in NSApp.terminate(nil) }
            }
            return
        }
        FaceHitches.shared.install()
        followBody()
        NSApp.setActivationPolicy(.regular)
        UNUserNotificationCenter.current().delegate = self
        FaceSession.shared.start()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"] != nil, !Self.endingWithBody else { return .terminateNow }
        Self.endingWithBody = true
        Task { @MainActor in
            _ = try? await FaceSession.shared.client.act(.quitBody)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows else { return true }
        Task {
            do { _ = try await ApplicationLifetime.shared.showWindow(destination: nil) }
            catch {
                let alert = NSAlert()
                alert.messageText = "The NativeAgent window could not open."
                alert.informativeText = error.localizedDescription
                alert.window.preventsApplicationTerminationWhenModal = false
                alert.runModal()
            }
        }
        return false
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        var route: [String: String] = [:]
        for (key, value) in content.userInfo {
            if let key = key as? String, let value = value as? String { route[key] = value }
        }
        let value = NotificationResponse(id: response.notification.request.identifier, action: response.actionIdentifier,
            text: (response as? UNTextInputNotificationResponse)?.userText, category: content.categoryIdentifier,
            route: route, title: content.title, body: content.body)
        await FaceReports.shared.submit(.notificationResponse(value))
    }
}

@MainActor @Observable final class FaceSession {
    static let shared = FaceSession()
    let client: PipeFaceClient
    let model: AppModel
    @ObservationIgnored private var router: FaceCallRouter?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var link: Task<Void, Never>?

    init() {
        let client = PipeFaceClient()
        self.client = client
        model = AppModel(client: client)
        ApplicationLifetime.shared.appModel = model
    }
    func start() {
        guard !started else { return }
        started = true
        link = Task { await run() }
    }

    private func run() async {
        let router = FaceCallRouter(client: client, pageImage: { [model] request in
            try await QuietSelfAdminRender.renderPage(request, appModel: model, appliedEpoch: request.epoch, appliedBarrier: request.barrier)
        }, showWindow: { destination in
            try await ApplicationLifetime.shared.showWindow(destination: destination)
        })
        self.router = router
        model.installChatFaceCalls(on: router)
        SettingsFaceCalls.install(on: router, appModel: model)
        MindFaceCalls.install(router: router, client: client)
        ShellFaceCalls.install(on: router, appModel: model)
        PaneLook.install(on: router, appModel: model)
        ShotgunController.shared.attach(appModel: model)
        HUDController.shared.attach(appModel: model)
        ShotgunController.shared.installCalls(on: router, client: client)
        do {
            try await client.openLinkRecord()
            await client.run(link: try await PipeFaceClient.openInheritedPipes(), router: router)
        }
        catch { await client.connectionFailed(error) }
        await FaceReports.shared.disconnect()
    }
}
