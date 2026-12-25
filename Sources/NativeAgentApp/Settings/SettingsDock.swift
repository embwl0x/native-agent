import AppKit
import BodyRuntime
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import notify
// Blueprint: | `SettingsDock.swift` | The permission guide is one task: it reads the grant, the System Settings window and, with Accessibility, that pane's list, and ends once, when the user closes it, the grant has been seen, or Settings no longer shows its pane |

@MainActor
final class SettingsDock {
    static let shared = SettingsDock()
    private var life: Task<Void, Never>?

    func show(for capability: SystemPermissionCapability, face: BodyFacePresentation) {
        let previous = life
        previous?.cancel()
        life = Task {
            await previous?.value
            guard SystemPermissionPreflight.keptInSettings.contains(capability), !Task.isCancelled else { return }
            await PermissionGuide(capability, face: face).run()
        }
    }

    func close() async {
        life?.cancel()
        await life?.value
    }
}

@MainActor
private final class PermissionGuide {
    private static let bundle = Bundle.main.bundleURL
    private static let appName = bundle.deletingPathExtension().lastPathComponent
    private static let listedNames = Set(([appName, FileManager.default.displayName(atPath: bundle.path)]
        + ["CFBundleDisplayName", "CFBundleName"].compactMap { Bundle.main.object(forInfoDictionaryKey: $0) as? String })
        .flatMap { [$0, $0 + ".app"] })

    private let capability: SystemPermissionCapability
    private let face: BodyFacePresentation
    private let opened = ProcessInfo.processInfo.systemUptime
    private let grant = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let window = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private let list = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    private var snapshot: SystemPermissionSnapshot?
    private var settings: (number: CGWindowID, frame: CGRect)?
    private var pane: SettingsPane?
    private var asked = false

    init(_ capability: SystemPermissionCapability, face: BodyFacePresentation) {
        self.capability = capability
        self.face = face
    }

    func run() async {
        let release = observe()
        defer {
            release()
            face.model.engine.settingsFeed.updateDock(nil, capability: capability.rawValue)
        }
        settings = SystemPermissionPreflight.settingsWindow(nil)
        await readGrant()
        do {
            try await drawn()
            let landed = try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask { try await self.present() }
                group.addTask { await self.followWindow() }
                group.addTask { await self.followList() }
                group.addTask { try await self.followGrant() }
                defer { group.cancelAll() }
                return try await group.next() ?? false
            }
            guard landed, asked, let pane, !Task.isCancelled,
                  await SystemPermissionPreflight.settingsPane()?.title == pane.title,
                  let front = NSWorkspace.shared.frontmostApplication,
                  front.bundleIdentifier == SystemPermissionPreflight.settingsBundleID else { return }
            front.hide()
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, face.isConnected else { return }
            face.model.setFailureStatus(error, action: "guide you through System Settings")
        }
    }

    private func observe() -> () -> Void {
        let (grant, window, list) = (self.grant.continuation, self.window.continuation, self.list.continuation)
        let moved: @Sendable () -> Void = { window.yield() }
        let changed: @Sendable () -> Void = { grant.yield(); window.yield(); list.yield() }
        let (own, trust, workspace) = (NotificationCenter.default, DistributedNotificationCenter.default(), NSWorkspace.shared.notificationCenter)
        var tokens: [(NotificationCenter, NSObjectProtocol)] = [
            (own, own.observeSynchronously(for: MacIntegrationPermissionStore.DidChange.self, queue: .main, using: changed)),
            (own, own.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in moved() }),
            (trust, trust.addObserver(forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { _ in changed() })
        ]
        tokens += [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                   NSWorkspace.didTerminateApplicationNotification].map { name in
            (workspace, workspace.addObserver(forName: name, object: nil, queue: .main) { _ in changed() })
        }
        let pointer = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]) { _ in moved() }
        var access: Int32 = 0
        let heard = unsafe notify_register_dispatch("com.apple.tcc.access.changed", &access, .main, { _ in changed() }) == 0
        let token = access
        changed()
        return {
            for (center, token) in tokens { center.removeObserver(token) }
            if let pointer { NSEvent.removeMonitor(pointer) }
            if heard { _ = notify_cancel(token) }
        }
    }

    private func present() async throws -> Bool {
        try await face.present(.showPermissionGuidance(capability: capability.rawValue, bodyBundleURL: Self.bundle.absoluteString,
                                                       window: settings?.frame))
        return false
    }

    private func followWindow() async -> Bool {
        var running = false
        var placed: (window: CGRect?, screens: [CGRect]) = (settings?.frame, NSScreen.screens.map(\.visibleFrame))
        for await _ in window.stream {
            let wasRunning = running
            running = SystemPermissionPreflight.settingsApp != nil
            let found = SystemPermissionPreflight.settingsWindow(settings?.number)
            if found == nil, settings != nil || wasRunning && !running { return false }
            settings = found
            let next = (window: found?.frame, screens: NSScreen.screens.map(\.visibleFrame))
            guard next != placed else { continue }
            placed = next
            do { _ = try await face.call(.placePermissionGuidance(window: next.window)) } catch { return false }
        }
        return false
    }

    private func followList() async -> Bool {
        for await _ in list.stream {
            guard let events = try? await MacAppSourceEvents.open(
                bundleID: SystemPermissionPreflight.settingsBundleID, context: MacOperationContext(observationMode: .passive)) else { continue }
            defer { events.cancel() }
            do {
                for try await _ in events.stream {
                    window.continuation.yield()
                    guard let read = await SystemPermissionPreflight.settingsPane(), !Task.isCancelled else { continue }
                    if let pane, pane.title != read.title, userActed { return false }
                    guard read != pane, pane != nil || read.apps != nil || !userActed else { continue }
                    pane = read
                    grant.continuation.yield()
                }
            } catch {}
            pane?.apps = nil
            publish()
        }
        return false
    }

    private var userActed: Bool {
        let since = ProcessInfo.processInfo.systemUptime - opened
        return [CGEventType.leftMouseDown, .keyDown].contains {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < since
        }
    }

    private func followGrant() async throws -> Bool {
        for await _ in grant.stream {
            guard await readGrant() == .allowed else { continue }
            try await drawn()
            try await Task.sleep(for: .seconds(1.2))
            if await readGrant() == .allowed { return true }
        }
        return false
    }

    @discardableResult private func readGrant() async -> PermissionSettingsFace.Dock.Step? {
        snapshot = await SystemPermissionPreflight.snapshot(capability)
        return publish()
    }

    private func drawn() async throws {
        try await face.model.engine.settingsFeed.deliverFaces()
        try await face.model.engine.face.flush(sink: face.connection)
    }

    @discardableResult private func publish() -> PermissionSettingsFace.Dock.Step? {
        guard let snapshot, !Task.isCancelled else { return nil }
        let dock = self.dock(snapshot)
        asked = asked || dock.step == .drag || dock.step == .turnOn
        face.model.engine.settingsFeed.updateDock(dock, capability: capability.rawValue)
        return dock.step
    }

    private func dock(_ snapshot: SystemPermissionSnapshot) -> PermissionSettingsFace.Dock {
        let name = capability.displayName, app = Self.appName
        switch snapshot.status {
        case .restricted:
            return .init(step: .notice, line: SystemPermissionPreflight.warningSummary(for: snapshot))
        case .granted where snapshot.needsRestart:
            return .init(step: .notice, line: "\(app) is on in \(name); it takes effect after one restart of \(app).")
        case .granted:
            return .init(step: .allowed, line: "\(app) is allowed in \(name).")
        case .denied, .notDetermined, .unknown:
            let unread = snapshot.status == .unknown ? SystemPermissionPreflight.warningSummary(for: snapshot) + " " : ""
            let listed = pane?.apps.map { !Self.listedNames.isDisjoint(with: $0.keys) }
            if listed == true {
                return .init(step: .turnOn, line: unread + "Turn on \(app)’s switch to allow \(name).", highlight: name)
            }
            return .init(step: .drag, line: unread + "Drag \(app) into the list to allow \(name). "
                + (listed == false ? "Its switch appears there: turn it on." : "If it’s already listed, turn on its switch."), highlight: name)
        }
    }
}
