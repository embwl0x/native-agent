import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `RendererProtection.swift` | Whole-renderer protected windows, lifecycle notifications, ordered acknowledged publication (one report under way and at most one after it, read as it goes, so a window being moved sends where it is and never where it was) and the HUD panels that yield to the agent's pointer, only those it would press on, each put back at its own depth when it is done unless it closed meanwhile |

@MainActor
@Observable
final class RendererProtection {
    static let shared = RendererProtection()

    private final class HeldWindow {
        weak var window: NSWindow?
        var permanent: Bool
        var entries: Set<UUID> = []
        init(_ window: NSWindow, permanent: Bool = true) { self.window = window; self.permanent = permanent }
    }

    private weak var client: PipeFaceClient?
    private weak var shotgun: NSWindow?
    private var held: [ObjectIdentifier: HeldWindow] = [:]
    private var observers: [NSObjectProtocol] = []
    private var submitted: ProtectedWindowsReport?
    private var publication: Task<Void, Error>?
    private var queued: Task<Void, Error>?
    private var jobs: [UUID: Task<Void, Error>] = [:]
    private var connected = false
    var isConnected: Bool { connected }
    private var pointerPasses: Set<UUID> = []
    private var passing = false
    private var yielding: [HUDPanel] = []

    func yields(_ window: NSWindow) -> Bool { yielding.contains { $0 === window } }

    func release(_ window: NSWindow) { yielding.removeAll { $0 === window } }

    private static var hudWindows: [NSWindow] {
        NSApp.windows.filter { ($0 is HUDPanel || $0 === HUDGhost.window) && $0.isVisible }
    }
    private func keyboardHeld() throws -> Bool {
        guard connected else { throw FaceWireError.disconnected }
        if NSApp.keyWindow?.isKeyWindow == true { return true }
        return try snapshot().windows.contains(where: \.keyHeld)
    }

    func requireKeyboardFree() throws {
        guard try !keyboardHeld() else {
            throw WireFailure(code: "person_keyboard_held", message: "A NativeAgent window has the keyboard; nothing was typed.", cause: nil,
                effects: .none)
        }
    }

    func preparePointer(operation: UUID, at point: CGPoint) throws {
        guard connected else { throw FaceWireError.disconnected }
        guard pointerPasses.insert(operation).inserted else { throw FaceWireError.invalidFeedOrder }
        guard point.x.isFinite, point.y.isFinite else { throw FaceWireError.invalidFeedOrder }
        let report = try snapshot()
        if let primary = NSScreen.screens.first {
            let target = NSWindow.windowNumber(at: NSPoint(x: point.x, y: primary.frame.height - point.y), belowWindowWithWindowNumber: 0)
            if NSApp.windows.contains(where: { window in
                window.windowNumber == target && window.isVisible && !window.isMiniaturized && !window.ignoresMouseEvents
                    && window !== shotgun && !(window is HUDPanel)
            }) {
                throw WireFailure(code: "person_window_at_pointer", message: "A NativeAgent window covers my pointer target.",
                    cause: "Move that window aside, or enable Shotgun before continuing Mac input.", effects: .none)
            }
        }
        let hud = Self.hudWindows
        for window in report.windows where CGRect(x: window.frame.x, y: window.frame.y,
            width: window.frame.width, height: window.frame.height).contains(point) {
            guard window.number == shotgun?.windowNumber || hud.contains(where: { $0.windowNumber == window.number }),
                  held.values.allSatisfy({ $0.window?.windowNumber != window.number }) else {
                throw WireFailure(code: "protected_entry_at_pointer", message: "Protected entry covers my pointer target.",
                    cause: "Finish or close protected entry before continuing Mac input.", effects: .none)
            }
            passing = true
        }
        shotgun?.ignoresMouseEvents = passing
        if passing, let primary = NSScreen.screens.first {
            let cocoa = NSPoint(x: point.x, y: primary.frame.height - point.y)
            for case let panel as HUDPanel in hud where panel.frame.contains(cocoa) {
                guard HUDTouch.takes(panel, cocoa) else {
                    panel.ignoresMouseEvents = true
                    continue
                }
                yielding.append(panel)
                panel.orderOut(nil)
            }
        }
    }

    func restorePointer(operation: UUID) throws {
        guard connected else { throw FaceWireError.disconnected }
        guard pointerPasses.remove(operation) != nil else { throw FaceWireError.invalidFeedOrder }
        if pointerPasses.isEmpty { passing = false }
        shotgun?.ignoresMouseEvents = passing
        if !passing { endYield() }
    }

    private func endYield() {
        let passed = yielding
        yielding.removeAll()
        let hud = HUDController.shared
        if hud.isOn { passed.sorted { hud.rank($0) < hud.rank($1) }.forEach { hud.layer($0) } }
        HUDTouch.shared.follow()
    }

    func connect(client: PipeFaceClient) {
        guard self.client == nil else { return }
        self.client = client
        connected = true
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            let closing = name == NSWindow.willCloseNotification
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notice in
                guard let window = notice.object as? NSWindow else { return }
                let id = ObjectIdentifier(window)
                let hud = MainActor.assumeIsolated { window is HUDPanel || window === HUDGhost.window }
                Task { @MainActor [weak self] in self?.changed(id, closing: closing, hud: hud) }
            }
            observers.append(token)
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.publish() }
            })
        }
    }

    func hold(window: NSWindow) async throws {
        try Task.checkCancellation()
        guard connected else { throw FaceWireError.disconnected }
        let id = ObjectIdentifier(window)
        if held[id] == nil { held[id] = HeldWindow(window) }
        held[id]?.permanent = true
        try await publishAndWait()
        try Task.checkCancellation()
        guard held[id]?.window === window else { throw CancellationError() }
    }

    func holdEntry(window: NSWindow, id entry: UUID) async throws {
        try Task.checkCancellation()
        guard connected else { throw FaceWireError.disconnected }
        let id = ObjectIdentifier(window)
        if held[id] == nil { held[id] = HeldWindow(window, permanent: false) }
        held[id]?.entries.insert(entry)
        do {
            try await publishAndWait()
            try Task.checkCancellation()
            guard held[id]?.window === window, held[id]?.entries.contains(entry) == true else { throw CancellationError() }
        } catch { releaseEntry(entry); throw error }
    }

    func releaseEntry(_ entry: UUID) {
        for (id, window) in held where window.entries.remove(entry) != nil {
            if window.entries.isEmpty, !window.permanent { held[id] = nil }
        }
        publish()
    }

    func publishShotgun(window: NSWindow?) {
        shotgun = window
        window?.ignoresMouseEvents = passing
        publish()
    }

    func publishAndWait() async throws {
        let task = try enqueue()
        try await task.value
        try Task.checkCancellation()
    }

    func disconnect() {
        connected = false
        shotgun?.ignoresMouseEvents = false
        pointerPasses.removeAll()
        passing = false
        endYield()
        for job in jobs.values { job.cancel() }
        jobs.removeAll()
        publication = nil
        queued = nil
        submitted = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        held.removeAll()
        shotgun = nil
        client = nil
    }

    private func changed(_ id: ObjectIdentifier, closing: Bool, hud: Bool) {
        let isShotgun = shotgun.map { ObjectIdentifier($0) == id } == true
        guard held[id] != nil || isShotgun || hud else { return }
        if closing {
            held.removeValue(forKey: id)
            if isShotgun { shotgun = nil }
        }
        publish()
    }

    func publish() {
        guard connected, client?.connectionID != nil else { return }
        do {
            _ = try enqueue()
        } catch { ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "protect this window") }
    }

    private func snapshot() throws -> ProtectedWindowsReport {
        guard connected, let connection = client?.connectionID else { throw FaceWireError.disconnected }
        var windows: [ObjectIdentifier: NSWindow] = [:]
        for (id, entry) in held {
            if let window = entry.window { windows[id] = window }
        }
        if let shotgun { windows[ObjectIdentifier(shotgun)] = shotgun }
        for window in Self.hudWindows { windows[ObjectIdentifier(window)] = window }
        guard !windows.isEmpty else { return .init(connection: connection, processID: ProcessInfo.processInfo.processIdentifier, windows: []) }
        guard let primary = NSScreen.screens.first else {
            throw WireFailure(code: "window_screen_unavailable", message: "The display geometry for this protected window is unavailable.",
                cause: "Reconnect a display before opening protected entry.", effects: .none)
        }
        var report: [ProtectedWindow] = []
        for window in windows.values {
            let number = window.windowNumber
            guard number > 0 else {
                throw WireFailure(code: "protected_window_unallocated", message: "The native host has no window-server identity.",
                    cause: "Create the empty host before opening protected entry.", effects: .none)
            }
            let frame = window.frame
            guard frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite, frame.height.isFinite else {
                throw WireFailure(code: "protected_window_geometry_invalid", message: "The protected window has invalid display geometry.",
                    cause: nil, effects: .none)
            }
            report.append(.init(number: number,
                frame: .init(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height),
                keyHeld: window.isKeyWindow,
                name: (window as? HUDPanel).map { HUDController.shared.standing($0) },
                holdsEntry: held[ObjectIdentifier(window)] != nil))
        }
        return .init(connection: connection, processID: ProcessInfo.processInfo.processIdentifier, windows: report.sorted { $0.number < $1.number })
    }

    private func enqueue() throws -> Task<Void, Error> {
        let report = try snapshot()
        if let queued { return queued }
        if submitted == report, let publication { return publication }
        let preceding = publication
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.jobs.removeValue(forKey: id) }
            if let preceding { _ = await preceding.result }
            try Task.checkCancellation()
            try await self?.send()
        }
        jobs[id] = task
        queued = task
        publication = task
        return task
    }

    private func send() async throws {
        queued = nil
        do {
            let report = try snapshot()
            guard submitted != report else { return }
            guard let client else { throw FaceWireError.disconnected }
            submitted = report
            switch try await client.act(.reportProtectedWindows(report)) {
            case .acknowledged: return
            case .failed(let failure), .refused(let failure): throw failure
            default:
                throw WireFailure(code: "window_protection_unconfirmed", message: "I did not acknowledge this window's protection.",
                    cause: "Keep protected entry closed until its registration is acknowledged.", effects: .unknown)
            }
        } catch {
            submitted = nil
            if !(error is CancellationError) { ApplicationLifetime.shared.appModel?.setFailureStatus(error, action: "protect this window") }
            throw error
        }
    }
}
