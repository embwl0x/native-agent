import NativeAgentCore
import BodyRuntime
import NativeAgentShared
import Foundation
import AppKit
import ServiceManagement
import PersistenceCore
import os
// Blueprint: | `AppDelegate+ProcessLifecycle.swift` | `AppDelegate`: Single-instance checks, launch alerts and login registration |

extension AppDelegate {
    @MainActor private static var faceProcess: BodyFaceProcess?
    @MainActor private static var initialFaceWindow: Task<Void, Never>?

    @MainActor
    static func installFaceProcess(dataRoot: URL, source: FaceFeedSource, handler: FaceActRouter, services: BodySettingsActHandler) throws {
        try Task.checkCancellation()
        guard faceProcess == nil else {
            throw WireFailure(code: "face_process_already_installed", message: "The window process owner is already installed.",
                              cause: nil, effects: .none)
        }
        faceProcess = BodyFaceProcess(bodyBundle: Bundle.main.bundleURL, dataRoot: dataRoot, source: source, handler: handler,
            connected: { sink in
                guard let process = await MainActor.run(body: { faceProcess }) else { throw FaceWireError.disconnected }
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
    }

    @MainActor
    static func openFaceWindow(destination: FaceDestination? = nil) async throws {
        try Task.checkCancellation()
        guard !quitWaitingForTurns else { throw CancellationError() }
        guard let faceProcess else {
            throw WireFailure(code: "face_process_unattached", message: "The window process owner has not attached.",
                              cause: nil, effects: .none)
        }
        switch try await faceProcess.showWindow(destination: destination) {
        case .acknowledged, .navigation: return
        case .failed(let failure), .refused(let failure): throw failure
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

    nonisolated static func terminateFromRunLoop() {
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { NSApplication.shared.terminate(nil) }
        }
    }

    @MainActor
    static func requestInitialFaceWindow() {
        guard faceProcess != nil, !quitWaitingForTurns else { return }
        initialFaceWindow = Task {
            do {
                try await openFaceWindow()
                ModuleLog.app("[face] initial window open acknowledged")
            } catch {
                guard !quitWaitingForTurns else { return }
                ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "open the window")
                presentFaceUnavailable(error)
            }
        }
    }

    @MainActor
    static func waitForInitialFaceWindow() async throws {
        await initialFaceWindow?.value
        guard !quitWaitingForTurns else { throw CancellationError() }
    }

    @MainActor
    static func requestFaceWindowIfInstalled(destination: FaceDestination? = nil) {
        guard faceProcess != nil, !quitWaitingForTurns else { return }
        Task {
            do { try await openFaceWindow(destination: destination) }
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
    static func closeFaceProcess() async {
        initialFaceWindow?.cancel()
        await faceProcess?.close()
        await initialFaceWindow?.value
    }

    @MainActor
    static func claimSingleAppInstance() -> Bool {
        guard let bundleId = Bundle.main.bundleIdentifier else { return true }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .first { $0.processIdentifier != currentPID && !$0.isTerminated }
        guard let existing else { return true }
        let existingPID = existing.processIdentifier
        let activated = existing.activate(options: [.activateAllWindows])
        if activated {
            ModuleLog.app("[launch] existing instance accepted activation (pid=\(existingPID)); exiting duplicate")
            return false
        }
        let remaining = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        guard !remaining.isEmpty else {
            ModuleLog.app("[launch] previous instance exited before activation; continuing launch")
            return true
        }
        let detail = "macOS returned false for the activation request."
        ModuleLog.app("[launch] existing-instance activation unavailable: \(detail)")
        Self.presentSingleInstanceActivationError(pids: remaining.map(\.processIdentifier), detail: detail)
        return false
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
    static func presentBackupRestoreError(_ detail: String, withdrawable: Bool) async -> Bool {
        ModuleLog.app("[launch] refusing to open data: \(detail)")
        NSApp.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "NativeAgent stopped before opening its data."
        alert.informativeText = detail
        alert.alertStyle = .critical
        alert.addButton(withTitle: "Quit")
        if withdrawable { alert.addButton(withTitle: "Withdraw Restore") }
        let choice = try? await FaceNativePanel.confirm(alert, activate: true)
        return withdrawable && choice == .alertSecondButtonReturn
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
        if service.status == .enabled { return }
        do {
            try service.register()
            ModuleLog.app("[app] registered for login auto-start")
        } catch {
            ModuleLog.app("[app] login auto-start register failed: %@", error.localizedDescription)
        }
    }

}
