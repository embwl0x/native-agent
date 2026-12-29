import NativeAgentCore
import BodyRuntime
import NativeAgentShared
import Foundation
import AppKit
import CoreSpotlight
import ServiceManagement
import PersistenceCore
import os
// Blueprint: | `AppDelegate+ProcessLifecycle.swift` | `AppDelegate`: Single-instance checks, launch alerts and login registration, the window process's one door (started as soon as the data is known to be there, when the user brought the app forward or a window of an earlier body still stands, which gets the keys back until the new one relieves it, and joined to the body once that stands; opening it, handing something over, what waits on the user, a notification's reply), the two ways this process asks itself to end (the user's quit, and being replaced) and a memory found in Spotlight opening that memory, or saying it is gone |

extension AppDelegate {
    @MainActor private static var faceProcess: BodyFaceProcess?
    @MainActor private static var initialFaceWindow: Task<Void, Never>?
    @MainActor private static var windowAhead: Task<Void, Never>?

    @MainActor
    static func beginFaceProcess(dataRoot: URL) {
        guard faceProcess == nil, !quitWaitingForTurns else { return }
        let process = BodyFaceProcess(bodyBundle: Bundle.main.bundleURL, dataRoot: dataRoot)
        faceProcess = process
        if NSApp.isActive {
            Task { await process.handBack() }
            openWindowAhead()
        } else if !process.standing.isEmpty { openWindowAhead(quietly: true) }
    }

    @MainActor
    func applicationDidBecomeActive(_ notification: Notification) {
        guard ApplicationLifetime.shared.appModel == nil else { return }
        Self.openWindowAhead()
    }

    @MainActor
    private static func openWindowAhead(quietly: Bool = false) {
        guard let faceProcess, windowAhead == nil, !quitWaitingForTurns else { return }
        windowAhead = Task {
            do { try await faceProcess.open(quietly: quietly) }
            catch { ModuleLog.app("[face] the window did not stand before the body: %@", error.localizedDescription) }
        }
    }

    @MainActor
    static func joinFaceProcess(source: FaceFeedSource, handler: FaceActRouter, services: BodyPlatformActHandler) throws {
        try Task.checkCancellation()
        guard let process = faceProcess else {
            throw WireFailure(code: "face_process_unattached", message: "The window process owner has not attached.",
                              cause: nil, effects: .none)
        }
        let body = FaceBody(source: source, handler: handler,
            connected: { sink in
                try await handler.attachRenderer(sink: sink, call: { request in try await process.call(request, connection: sink) })
                await services.rendererConnected(sink)
            }, disconnected: { connection, detail, acceptedWindowOpen in
                if let connection {
                    do { try await handler.detachRenderer(sink: connection) }
                    catch { ModuleLog.app("[face] release failed: %@", error.localizedDescription) }
                }
                await services.rendererDisconnected(connection)
                ModuleLog.app("[face] connection closed: %@", detail)
                await MainActor.run {
                    guard acceptedWindowOpen, !quitWaitingForTurns else { return }
                    Task {
                        do { try await openFaceWindow() }
                        catch { ModuleLog.app("[face] window did not come back: %@", error.localizedDescription) }
                    }
                }
            })
        Task { await process.join(body) }
    }

    @MainActor
    static func openFaceWindow(destination: FaceDestination? = nil, summon: Bool = false) async throws {
        try await askWindow { try await summon ? $0.summon(orShow: destination) : $0.showWindow(destination: destination) }
    }

    @MainActor
    static func showWaiting() async throws { try await askWindow { try await $0.showWaiting() } }

    @MainActor
    static func showWaitingIfInstalled() {
        guard faceProcess != nil, !quitWaitingForTurns else { return }
        Task {
            do { try await showWaiting() }
            catch {
                guard !quitWaitingForTurns, !(error is CancellationError) else { return }
                presentFaceUnavailable(error)
            }
        }
    }

    @MainActor
    static func windowStands() async throws {
        guard let faceProcess, !quitWaitingForTurns else { throw CancellationError() }
        try await faceProcess.open(quietly: true)
    }

    @MainActor
    static func carry(_ reply: BannerReply) async throws -> WireFailure? {
        guard let faceProcess, !quitWaitingForTurns else { throw CancellationError() }
        switch try await faceProcess.carry(reply) {
        case .acknowledged: return nil
        case .refused(let failure): return failure
        case .failed(let failure): throw failure
        case .cancelled: throw CancellationError()
        default: throw FaceWireError.invalidFeedOrder
        }
    }

    @MainActor
    static func handOver(_ handed: HandOver) {
        guard faceProcess != nil, !quitWaitingForTurns else { return }
        Task {
            do { try await askWindow { try await $0.handOver(handed) } }
            catch {
                guard !quitWaitingForTurns, !(error is CancellationError) else { return }
                ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "bring up the chat")
                NativeAgentNotifications.post(title: "I couldn't bring up the chat", body: error.localizedDescription)
            }
        }
    }

    @MainActor
    private static func askWindow(_ ask: (BodyFaceProcess) async throws -> FaceReply) async throws {
        try Task.checkCancellation()
        guard !quitWaitingForTurns else { throw CancellationError() }
        guard let faceProcess else {
            throw WireFailure(code: "face_process_unattached", message: "The window process owner has not attached.",
                              cause: nil, effects: .none)
        }
        let reply = try await ask(faceProcess)
        switch reply {
        case .acknowledged, .navigation: return
        case .failed(let failure), .refused(let failure): throw failure
        case .cancelled: throw CancellationError()
        default: throw FaceWireError.invalidFeedOrder
        }
    }

    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: { $0.absoluteString == "nativeagent://contacts" }) else { return }
        Task { @MainActor in
            do {
                try await ApplicationLifetime.shared.prepare()
                SettingsLink.open(.connectors)
            } catch { Self.presentFaceUnavailable(error) }
        }
    }

    @MainActor
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let memory = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return false }
        Task { await Self.openMemory(memory) }
        return true
    }

    @MainActor
    private static func openMemory(_ id: String) async {
        do {
            try await ApplicationLifetime.shared.prepare()
            try await waitForInitialFaceWindow()
            guard let model = ApplicationLifetime.shared.appModel else { throw FaceWireError.disconnected }
            var gone: (any Error)?
            do { try await model.engine.checkMemoryOpens(id) } catch { gone = error }
            try await openFaceWindow(destination: .init(page: "memories", item: gone == nil ? MemoriesFaceTarget.memory(id).row : nil,
                                                        session: nil, message: nil))
            if let gone { model.systemToasts.push(error: gone.localizedDescription) }
        } catch is CancellationError {
        } catch { presentFaceUnavailable(error) }
    }

    @MainActor
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        guard Self.faceProcess != nil else { return false }
        Self.requestFaceWindowIfInstalled()
        return false
    }

    @MainActor
    static func presentFaceUnavailable(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "The NativeAgent window could not open."
        alert.informativeText = "\(error.localizedDescription)\n\nI keep running. Reopen NativeAgent to try the window again."
        alert.alertStyle = .critical
        Task {
            NSApp.setActivationPolicy(.regular)
            _ = try? await FaceNativePanel.confirm(alert, activate: true)
            NSApp.setActivationPolicy(.accessory)
        }
    }

    @MainActor private(set) static var leavingAsked: BodyLeaving?

    @MainActor static func updateRelaunches() { leavingAsked = .replaced }

    @MainActor static var installerWaits: Bool {
        let app = Bundle.main.bundleURL, staged = "." + app.lastPathComponent + ".tmp."
        let beside = (try? FileManager.default.contentsOfDirectory(atPath: app.deletingLastPathComponent().path)) ?? []
        return beside.contains { name in
            name.hasPrefix(staged) && Int32(name.dropFirst(staged.count)).map { kill($0, 0) == 0 } == true
        }
    }

    nonisolated static func quitFromRunLoop() { leaveFromRunLoop(.quit) }
    nonisolated static func terminateFromRunLoop() { leaveFromRunLoop(.replaced) }

    nonisolated private static func leaveFromRunLoop(_ leaving: BodyLeaving) {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                if leavingAsked == nil { leavingAsked = leaving }
                NSApplication.shared.terminate(nil)
            }
        }
    }

    @MainActor
    static func requestInitialFaceWindow() {
        guard let faceProcess, !quitWaitingForTurns else { return }
        initialFaceWindow = Task {
            do {
                if windowAhead == nil { try await openFaceWindow() } else { try await faceProcess.open() }
                ModuleLog.app("[face] initial window open acknowledged")
            } catch {
                guard !quitWaitingForTurns else { return }
                ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "open the window")
                presentFaceUnavailable(error)
            }
        }
    }

    @MainActor static var windowIsWanted: Bool { windowAhead != nil || !ApplicationLifetime.shared.startsQuietly || NSApp.isActive }

    @MainActor
    static func waitForInitialFaceWindow() async throws {
        await initialFaceWindow?.value
        guard !quitWaitingForTurns else { throw CancellationError() }
    }

    @MainActor
    static func requestFaceWindowIfInstalled(destination: FaceDestination? = nil, summon: Bool = false) {
        guard faceProcess != nil, !quitWaitingForTurns else { return }
        Task {
            do { try await openFaceWindow(destination: destination, summon: summon) }
            catch {
                guard !quitWaitingForTurns else { return }
                let alert = NSAlert()
                alert.messageText = "The NativeAgent window could not open."
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                _ = try? await FaceNativePanel.confirm(alert, activate: true)
            }
        }
    }

    @MainActor
    static func closeFaceProcess(_ leaving: BodyLeaving) async {
        windowAhead?.cancel()
        initialFaceWindow?.cancel()
        await faceProcess?.close(leaving)
        await windowAhead?.value
        await initialFaceWindow?.value
    }

    @MainActor
    static func claimSingleAppInstance() -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier else { return true }
        let others = otherInstances(of: bundleId)
        guard let existing = others.first else { return true }
        let existingPID = existing.processIdentifier
        if others.count == 1, (try? RootHold.holder(of: PersistenceCore.defaultDataRoot())) == .leaving {
            ModuleLog.app("[launch] the existing instance is quitting (pid=\(existingPID)); continuing launch")
            return true
        }
        let activated = existing.activate(options: [.activateAllWindows])
        if activated {
            ModuleLog.app("[launch] existing instance accepted activation (pid=\(existingPID)); exiting duplicate")
            return false
        }
        let remaining = otherInstances(of: bundleId)
        guard !remaining.isEmpty else {
            ModuleLog.app("[launch] previous instance exited before activation; continuing launch")
            return true
        }
        let detail = "macOS returned false for the activation request."
        ModuleLog.app("[launch] existing-instance activation unavailable: \(detail)")
        Self.presentSingleInstanceActivationError(pids: remaining.map(\.processIdentifier), detail: detail)
        return false
    }

    private static func otherInstances(of bundleId: String) -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).filter {
            $0.processIdentifier != getpid() && !$0.isTerminated && (kill($0.processIdentifier, 0) == 0 || errno == EPERM)
        }
    }

    @MainActor
    static func presentSingleInstanceActivationError(pids: [pid_t], detail: String) {
        NSApp.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "NativeAgent cannot activate the existing app instance."
        alert.informativeText = """
            \(detail) Running NativeAgent process IDs: \(pids.map { String($0) }.joined(separator: ", ")). This duplicate will exit. Open the existing \
            NativeAgent window from the Dock or inspect those processes in Activity Monitor.
            """
        alert.alertStyle = .critical
        alert.runModal()
    }

    @MainActor
    static func presentPublicReleaseDataRootError(_ detail: String) async {
        ModuleLog.app("[paths] refusing to start NativeAgent after public-release data preparation failure: \(detail)")
        NSApp.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "NativeAgent could not create the public-release install marker."
        alert.informativeText = detail
        alert.alertStyle = .critical
        _ = try? await FaceNativePanel.confirm(alert, activate: true)
    }

    @MainActor
    static func presentRootInUse() async {
        NSApp.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "Another NativeAgent is using this data."
        alert.informativeText = "This one opens as soon as the other one quits."
        alert.addButton(withTitle: "Quit")
        _ = try? await FaceNativePanel.confirm(alert, activate: true)
    }

    @MainActor
    static func presentDataUnavailable(_ detail: String) async {
        ModuleLog.app("[launch] refusing to open data: \(detail)")
        NSApp.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "NativeAgent stopped before opening its data."
        alert.informativeText = detail
        alert.alertStyle = .critical
        alert.addButton(withTitle: "Quit")
        _ = try? await FaceNativePanel.confirm(alert, activate: true)
    }

    @MainActor
    static func confirmLaunchWithMissingRoots(_ missing: [String]) async -> Bool {
        ModuleLog.app("[paths] launch roots missing: %@", missing.joined(separator: " | "))
        NSApp.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "NativeAgent cannot find its data."
        alert.informativeText = missing.joined(separator: "\n\n")
            + "\n\nContinuing starts with what is named above, and anything missing is created empty."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Continue Anyway")
        return (try? await FaceNativePanel.confirm(alert, activate: true)) == .alertSecondButtonReturn
    }


    static func registerLoginItemInBackground() {
        if ProcessInfo.processInfo.environment["NATIVE_AGENT_SKIP_LOGIN_ITEM_REGISTER"] != "1" {
            Task.detached(priority: .background) {
                await AppDelegate.registerLoginItemIfNeeded()
            }
        }
    }

    static func registerLoginItemIfNeeded() async {
        let bundlePath = Bundle.main.bundlePath
        guard InstallPaths.allowsLoginItem(bundlePath: bundlePath) else {
            ModuleLog.app("[app] skipped login auto-start registration for non-installed bundle: %@", bundlePath)
            return
        }
        let service = SMAppService.mainApp
        guard service.status == .notRegistered else { return }
        do {
            try service.register()
            ModuleLog.app("[app] registered for login auto-start")
        } catch {
            ModuleLog.app("[app] login auto-start register failed: %@", error.localizedDescription)
        }
    }

}
