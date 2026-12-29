import Darwin
import Dispatch
import Observation
import SwiftUI
import AppKit
import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `NativeAgentFaceApp.swift` | Copied window bootstrap; its only agent owner is the inherited pipe client; it draws what the window last held while it connects, and goes on drawing what it holds when its body has gone; it goes only by the user's quit, its body's word that the user quit, or a new window's ask (SIGTERM), each once what it holds has landed on disk (`go`, `HeldPicture.end`); an accessory until it has the seat (`WindowSuccession`); its Dock icon's menu asks and shows what waits on the user; started only to carry something (`comesQuietly`), it opens no window until one is asked for |

@main
struct NativeAgentFaceApp: App {
    @NSApplicationDelegateAdaptor(FaceAppDelegate.self) private var delegate
    @State private var session = FaceSession.shared
    @State private var appearance = AppearanceController.shared

    var body: some Scene {
        Window("NativeAgent", id: ApplicationLifetime.mainSceneID) {
            Group {
                switch session.client.state {
                case .connecting where !session.model.picture.stands, .closed where !session.model.preferencesAreRead:
                    ShellLoadingState(text: "I’m getting ready on this Mac…")
                        .padding(NativeAgentSpacing.xl)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .overlay(alignment: .top) { AwayLine().padding(.top, NativeAgentSpacing.md) }
                        .background { ShellSheet() }
                case .connecting, .connected, .closed:
                    MainWindowContent()
                        .environment(session.model)
                        .environment(\.colorScheme, appearance.colorScheme)
                case .failed(let detail):
                    NativeEmptyState(title: "I couldn't connect", detail: detail,
                                     action: ShellStateAction(title: "Close") { NSApp.terminate(nil) })
                        .textSelection(.enabled)
                        .background { ShellSheet() }
                }
            }
            .frame(minWidth: ShellWindowChrome.minimumSize.width, minHeight: ShellWindowChrome.minimumSize.height)
            .modifier(WindowSheetRoom())
            .background { MainWindowFrame() }
            .onChange(of: session.model.facePreference(AppearanceController.preferenceKey, as: Bool.self), initial: true) { _, dark in
                if let dark { appearance.setPreferDark(dark) }
            }
            .onChange(of: session.model.presentationHistory, initial: true) { _, reading in
                if let reading { PresentationOccurrence.received(reading, appModel: session.model) }
            }
            .onChange(of: session.model.face.slot(.microphone).select("held", as: MicrophoneFace.self) { $0?.isHeld == true }, initial: true) { _, held in
                VoiceNoteBubble.microphoneIsHeld = held
            }
        }
        .defaultSize(MainWindowFrame.openingSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(WindowSuccession.shared.opensMain ? .presented : .suppressed)
        .windowStyle(.hiddenTitleBar)
        .commands {
            ChatFocusedCommands()
            ShellViewCommands(appModel: session.model)
            TranscriptSizeCommands()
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
                appModel.startConversation()
            }.keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button(SoftwareUpdateSettingsFace.checkTitle) {
                appModel.enqueueWindowAction(.updates)
            }
            Button("Refresh status") { appModel.manualRefreshRequest = UUID() }.keyboardShortcut("r", modifiers: .command)
        }
        CommandGroup(after: .windowList) {
            Button("Browser") {
                appModel.enqueueWindowAction(.browser)
            }.keyboardShortcut("b", modifiers: [.command, .option])
            SettingsDockMenu()
        }
        CommandMenu("Navigate") {
            Button("Command palette…") { NotificationCenter.default.post(OpenCommandPaletteRequest()) }
                .keyboardShortcut("k", modifiers: .command)
            let entries = appModel.shellLayout.map(NavigateMenuPresentation.entries) ?? []
            ForEach(entries) { entry in
                Button(entry.title) { ApplicationLifetime.shared.request(.sidebar(entry.item)) }
                    .keyboardShortcut(entry.shortcut.map { KeyboardShortcut(KeyEquivalent($0), modifiers: .command) })
            }
            Button("Knowledge graph") { ApplicationLifetime.shared.request(.sidebar(.knowledge)) }
            Button("Approvals") { ApplicationLifetime.shared.request(.activity(.approvals)) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
            if !entries.contains(where: { $0.item == .inboxPolicy }) {
                Button("Inbox") { ApplicationLifetime.shared.request(.sidebar(.inboxPolicy)) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
    }
}

@MainActor final class FaceAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static let comesQuietly = ProcessInfo.processInfo.environment[FaceEnvelope.quietKey] != nil
    static let body = getppid()
    static let bodyApp = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let hasBody = ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"] != nil
    private(set) static var leaving = false
    private static var going = false
    private var asked: DispatchSourceSignal?
    private var inboxShortcut: Any?

    static func go() {
        guard !going else { return }
        going = true
        Task { @MainActor in
            await FaceSession.shared.model.picture.end()
            WindowSuccession.shared.handOver()
            exit(0)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard Self.hasBody else { return }
        _ = Self.body
        signal(SIGTERM, SIG_IGN)
        let asked = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        asked.setEventHandler { MainActor.assumeIsolated { FaceAppDelegate.go() } }
        asked.resume()
        self.asked = asked
        if WindowSuccession.shared.seated { NSApp.setActivationPolicy(.regular) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Self.hasBody else {
            NSWorkspace.shared.openApplication(at: Self.bodyApp, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                Task { @MainActor in NSApp.terminate(nil) }
            }
            return
        }
        inboxShortcut = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .shift],
                  event.charactersIgnoringModifiers?.lowercased() == "i" else { return event }
            MainActor.assumeIsolated { _ = ApplicationLifetime.shared.request(.sidebar(.inboxPolicy)) }
            return nil
        }
        FaceHitches.shared.install()
        FaceAwake.shared.install()
        if WindowSuccession.shared.seated, !Self.comesQuietly { NSApp.activate() }
        UNUserNotificationCenter.current().delegate = self
        FaceSession.shared.start()
        WindowSuccession.shared.whenSeated { NotificationAnswers.shared.sendKept() }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        if Self.hasBody, WindowSuccession.shared.seated { FaceSession.shared.model.picture.saveAgain() }
    }

    func applicationDidResignActive(_ notification: Notification) { FaceSession.shared.model.picture.keepNow() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.hasBody else { return .terminateNow }
        guard !Self.leaving else { return .terminateLater }
        Self.leaving = true
        Task { @MainActor in
            await FaceSession.shared.model.picture.end()
            if FaceSession.shared.client.bodyLeft { WindowAway.shared.quitNext() } else { _ = try? await FaceSession.shared.client.act(.quitBody) }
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

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Ask", action: #selector(askFromDock), keyEquivalent: "").target = self
        menu.addItem(withTitle: FaceSession.shared.model.forYou ?? "What's new", action: #selector(showWaitingFromDock), keyEquivalent: "").target = self
        return menu
    }

    @objc private func askFromDock() { Task { await FaceSession.shared.model.take(HandOver()) } }
    @objc private func showWaitingFromDock() { FaceSession.shared.model.showWaiting() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        var route: [String: String] = [:]
        for (key, value) in content.userInfo {
            if let key = key as? String, let value = value as? String { route[key] = value }
        }
        let value = NotificationResponse(id: response.notification.request.identifier, action: response.actionIdentifier,
            text: (response as? UNTextInputNotificationResponse)?.userText, category: content.categoryIdentifier,
            route: route, title: content.title, body: content.body)
        await NotificationAnswers.shared.take(value)
    }
}

@MainActor @Observable final class FaceSession {
    static let shared = FaceSession()
    static let displayFrame = DisplayFrame()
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
        model.picture.open(in: model)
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
        let joins = Observations { [client] in client.isConnected && client.connectionID != nil }
        let reporting = Task { [client] in
            for await joined in joins where joined {
                WindowAway.shared.bodyStands()
                FaceReports.shared.connect(client)
                RendererProtection.shared.publish()
            }
        }
        defer { reporting.cancel() }
        await WindowSuccession.shared.relieve(model)
        do {
            try await client.openLinkRecord()
            await client.run(link: try await PipeFaceClient.openInheritedPipes(), router: router)
        }
        catch { await client.connectionFailed(error) }
        await FaceReports.shared.disconnect()
    }
}
