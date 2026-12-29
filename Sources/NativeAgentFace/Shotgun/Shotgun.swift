import NativeAgentShared

// Blueprint: | `Shotgun.swift` | `ShotgunController`: user-only driving chat; scoped Stop/Resume, placement and fade settlement |

import AppKit
import Foundation
import Observation
import QuartzCore
import SwiftUI

final class ShotgunPanel: NSPanel {
    static let fullStyle: NSWindow.StyleMask = [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel]
    static let pillStyle: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
    static let minSize = NSSize(width: 320, height: 360)
    static let maxSize = NSSize(width: 640, height: 900)

    init() {
        super.init(
            contentRect: NSRect(origin: .zero, size: ShotgunController.defaultSize),
            styleMask: Self.fullStyle,
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        sharingType = .readOnly
        setFull(true)
    }

    func setFull(_ full: Bool) {
        styleMask = full ? Self.fullStyle : Self.pillStyle
        contentMinSize = full ? Self.minSize : NSSize(width: 60, height: 24)
        contentMaxSize = full ? Self.maxSize : NSSize(width: 640, height: 200)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(button)?.isHidden = true
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

extension ShotgunShortcut {
    var menuModifiers: SwiftUI.EventModifiers? {
        switch self {
        case .optionSpace: .option
        case .controlOptionSpace: [.control, .option]
        case .shiftCommandSpace: [.shift, .command]
        case .off: nil
        }
    }
}

@MainActor
@Observable
final class ShotgunController: NSObject, NSWindowDelegate {
    static let shared = ShotgunController()
    static let enabledKey = "NativeAgent.shotgun.enabled"
    static let cornerKey = "NativeAgent.shotgun.corner"
    static let sizeKey = "NativeAgent.shotgun.size"
    static let defaultSize = NSSize(width: 400, height: 560)
    static let margin: CGFloat = 16

    private(set) var isShown = false
    private(set) var collapsed = false
    var typing = false
    var driverAllowed: Bool? {
        appModel?.face.slot(.macControl).select("driverAllowed", as: MacControlFace.self) { $0?.driverAllowed }
    }

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private var panel: ShotgunPanel?
    @ObservationIgnored private var hiddenMain: NSWindow?
    @ObservationIgnored private var stepAsideInFlight: (fade: ScopedWaiter, task: Task<Void, Error>)?
    @ObservationIgnored private var stepAsideWork: [String: Task<Void, Error>] = [:]
    @ObservationIgnored private var displacedMainWork: Task<Void, Error>?
    private(set) var driver: DriverIdentity? {
        didSet { if let driver { selectedSessionID = driver.session } }
    }
    private(set) var selectedSessionID: String?
    @ObservationIgnored private var placing = false
    @ObservationIgnored private var turnChanges: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var clickAwayMonitor: Any?
    @ObservationIgnored private let agentPointer = AgentPointerOverlay()
    @ObservationIgnored private let agentMark = AgentMark()
    @ObservationIgnored private var lastAgentPoint: CGPoint?

    private override init() { super.init() }

    func attach(appModel: AppModel) {
        guard self.appModel == nil else { return }
        self.appModel = appModel
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in Task { @MainActor in ShotgunController.shared.appBecameActive() } })
        observers.append(center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in ShotgunController.shared.windowBecameKey(NSApp.keyWindow) }
        })
        observeTurns()
    }


    func toggle() {
        if isShown { hide() } else { show(from: nil, makeKey: true) }
    }

    func comeForward() -> String? {
        show(from: nil, makeKey: true)
        setCollapsed(false)
        return selectedSessionID
    }

    func unfold() { setCollapsed(false) }

    func expand() {
        let main = hiddenMain ?? Self.mainWindow()
        hiddenMain = nil
        hide()
        NSApp.activate()
        if let main {
            main.alphaValue = 1
            main.makeKeyAndOrderFront(nil)
        } else {
            ApplicationLifetime.shared.request(.sidebar(.chat))
        }
        if let appModel, let session = selectedSessionID {
            if main != nil { ApplicationLifetime.shared.request(.sidebar(.chat)) }
            if appModel.activeChatSessionId != session { appModel.openConversation(session) }
        }
    }

    func close() { hide() }

    func yieldHiddenMain() -> NSWindow? {
        let main = hiddenMain
        hiddenMain = nil
        hide()
        return main
    }

    func resume() {
        guard let appModel, let session = selectedSessionID else { return }
        guard NativePersonInput.currentActivation else { return }
        guard let generation = appModel.face.slot(.macControl).value(as: MacControlFace.self)?.handoffGeneration else {
            appModel.statusText = "Mac control has no confirmed hand-back generation."
            return
        }
        Task { @MainActor in
            do {
                try await appModel.client.act(.handBackMacControl(expectedGeneration: generation)).checkedAcknowledgement()
                if case .rejected(let message) = await appModel.startChatTurnForSession(
                    "Mac control has returned; continue from the recorded results.", sessionId: session
                ) { appModel.statusText = message }
            } catch { appModel.setFailureStatus(error, action: "resume Mac control") }
        }
    }

    func giveKeyboardBack() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        publish()
    }

    func setDone(_ done: Bool) {
        if let clickAwayMonitor { NSEvent.removeMonitor(clickAwayMonitor) }
        clickAwayMonitor = nil
        guard done else {
            setCollapsed(false)
            return
        }
        guard isShown, !collapsed else { return }
        clickAwayMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            Task { @MainActor in
                let point = NSEvent.mouseLocation
                guard ShotgunController.shared.panel?.frame.contains(point) != true else { return }
                ShotgunController.shared.collapse()
            }
        }
    }

    private func collapse() {
        if let clickAwayMonitor { NSEvent.removeMonitor(clickAwayMonitor) }
        clickAwayMonitor = nil
        guard isShown else { return }
        setCollapsed(true)
    }

    private func setCollapsed(_ fold: Bool) {
        guard collapsed != fold else { return }
        collapsed = fold
        guard let panel else { return }
        placing = true
        panel.setFull(!fold)
        if !fold {
            let corner = NSPoint(x: panel.frame.maxX, y: panel.frame.minY)
            let size = savedSize()
            panel.setFrame(clampToScreen(NSRect(x: corner.x - size.width, y: corner.y,
                                                width: size.width, height: size.height),
                                         screen: panel.screen), display: true)
        }
        placing = false
        publish()
    }


    private func drivingSession() -> DriverIdentity? {
        guard let appModel else { return nil }
        guard let turns = appModel.turnSessionsFace else { return nil }
        let active = appModel.activeChatSessionId
        guard appModel.turnPart("busyWithPreview", for: active, { $0?.isBusy == true && $0?.preview != nil }),
              let id = turns.activeTurnIDs[active] else { return nil }
        return DriverIdentity(session: active, turn: id)
    }

    private func observeTurns() {
        turnChanges?.cancel()
        let changes = Observations { [weak self] () -> (busy: Bool, inFlight: Set<String>)? in
            _ = self?.drivingSession()
            guard let model = self?.appModel, let turns = model.turnSessionsFace else { return nil }
            let busy = turns.activeTurnIDs.keys.contains { turns.busySessionIDs?.contains($0) == true }
            return (busy, turns.inFlightTurnIDs)
        }
        turnChanges = Task { [weak self] in
            var observedTurns: Set<String> = []
            for await state in changes {
                guard !Task.isCancelled, let self else { return }
                let busy = state?.busy
                if let current = state?.inFlight {
                    for turn in observedTurns.subtracting(current) { stepAsideWork[turn] = nil }
                    observedTurns = current
                }
                if busy == false { agentPointer.fade() }
                releaseDriverIfDone()
                if driver == nil, busy != true, let main = hiddenMain {
                    hiddenMain = nil
                    main.alphaValue = 1
                    main.orderFront(nil)
                    hide()
                }
            }
        }
    }

    private func releaseDriverIfDone() {
        if let driver, let turns = appModel?.turnSessionsFace, !turns.inFlightTurnIDs.contains(driver.turn) {
            self.driver = nil
        }
    }

    func stepAsideForScreen(driver named: DriverIdentity?) async throws {
        try Task.checkCancellation()
        let driving = named ?? drivingSession()
        if let driving { driver = driving }
        let hud = HUDController.shared.isOn
        let enabled = appModel?.facePreference(Self.enabledKey, as: Bool.self)
        if !hud, enabled == nil {
            throw WireFailure(code: "shotgun_preference_unavailable", message: "Shotgun's setting has not reached this window.",
                cause: "Wait for my settings face before moving the window aside.", effects: .none)
        }
        let held = driving.flatMap { stepAsideWork[$0.turn] }
        if let pending = stepAsideInFlight?.task {
            if held == nil, let driving { stepAsideWork[driving.turn] = pending }
            try await pending.value
            try await held?.value
        } else if let held {
            try await held.value
        } else if enabled == true, hiddenMain != nil, let displacedMainWork {
            if let driving { stepAsideWork[driving.turn] = displacedMainWork }
            try await displacedMainWork.value
        } else if !hud, enabled == true, let main = Self.mainWindow(), main.isVisible, !main.isMiniaturized {
            let faded = ScopedWaiter()
            let work = Task {
                defer { if stepAsideInFlight?.fade === faded { stepAsideInFlight = nil } }
                await faded.park()
                try Task.checkCancellation()
                try await synchronizeProtection()
            }
            stepAsideInFlight = (faded, work)
            if let driving { stepAsideWork[driving.turn] = work }
            displacedMainWork = work
            stepAside(main) { faded.resume() }
            try await work.value
        }
        try Task.checkCancellation()
        if HUDController.shared.isOn { try await synchronizeProtection() }
    }

    func showPointer(_ presentation: PointerPresentation) async throws {
        if let driver = presentation.driver { self.driver = driver }
        let point = CGPoint(x: presentation.x, y: presentation.y)
        lastAgentPoint = point
        agentMark.dissolve()
        try agentPointer.show(at: point, pressed: presentation.pressed, name: presentation.name ?? appModel?.agentDisplayName ?? "")
        try await agentPointer.synchronize()
    }

    func showMark(_ mark: MarkPresentation?) async throws -> FaceReply {
        guard var mark else {
            agentMark.dissolve()
            return .acknowledged
        }
        if let own = mark.own {
            guard let frame = OwnControls.screenFrame(of: own) else {
                return .refused(.init(code: OwnControlName.absentCode, message: "No control named \"\(own.rawValue)\" is showing now.",
                                      cause: nil, effects: .none))
            }
            mark.x = frame.minX
            mark.y = frame.minY
            mark.w = frame.width
            mark.h = frame.height
            mark.pid = ProcessInfo.processInfo.processIdentifier
        }
        try await agentMark.show(mark, name: mark.name ?? appModel?.agentDisplayName ?? "")
        return .acknowledged
    }

    func handsMoved(_ named: DriverIdentity?) async throws {
        agentMark.dissolve()
        try await stepAsideForScreen(driver: named)
    }

    nonisolated static func animationCompletion(
        _ completion: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable () -> Void {
        { Task { @MainActor in completion() } }
    }

    private func stepAside(_ main: NSWindow, completion: @escaping @MainActor @Sendable () -> Void) {
        setCollapsed(false)
        show(from: Self.composerRect(in: main.frame), makeKey: false)
        hiddenMain = main
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NativeAgentMotion.windowFadeDuration
            main.animator().alphaValue = 0
        }, completionHandler: Self.animationCompletion {
            defer { completion() }
            guard ShotgunController.shared.hiddenMain === main else { return }
            main.orderOut(nil)
            main.alphaValue = 1
        })
    }

    private func appBecameActive() {
        guard hiddenMain != nil else { return }
        expand()
    }

    private func windowBecameKey(_ window: NSWindow?) {
        guard let window, window !== panel, window === Self.mainWindow() else { return }
        if hiddenMain === window { hiddenMain = nil }
        if isShown { hide() }
    }


    private func makePanel() -> ShotgunPanel {
        if let panel { return panel }
        let panel = ShotgunPanel()
        if let appModel {
            let hosting = NSHostingView(rootView: AnyView(
                ShotgunView { size in ShotgunController.shared.pillSizeChanged(size) }
                    .environment(appModel)
            ))
            hosting.sizingOptions = []
            panel.contentView = hosting
        }
        panel.delegate = self
        self.panel = panel
        return panel
    }

    func layAhead() {
        guard panel == nil, appModel?.facePreference(Self.enabledKey, as: Bool.self) == true else { return }
        let panel = makePanel()
        applyAppearance(AppearanceController.shared.appearance)
        placing = true
        panel.setFrame(placedFrame(), display: false)
        placing = false
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    func applyAppearance(_ appearance: NSAppearance?) {
        panel?.appearance = appearance
    }

    private func show(from start: NSRect?, makeKey: Bool) {
        if makeKey { typing = true }
        if !isShown { selectedSessionID = driver?.session ?? appModel.flatMap { $0.activeChatSessionId.isEmpty ? nil : $0.activeChatSessionId } }
        let panel = makePanel()
        applyAppearance(AppearanceController.shared.appearance)
        if isShown {
            panel.orderFrontRegardless()
            if makeKey { panel.makeKey() }
            return
        }
        isShown = true
        setCollapsed(false)
        let target = placedFrame()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        placing = true
        panel.alphaValue = 0
        panel.setFrame(
            reduceMotion ? target : NSRect(origin: (start ?? target).origin, size: target.size),
            display: false
        )
        panel.orderFrontRegardless()
        if makeKey { panel.makeKey() }
        publish()
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? NativeAgentMotion.settleDuration : NativeAgentMotion.springDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            if !reduceMotion { panel.animator().setFrame(target, display: true) }
        }, completionHandler: Self.animationCompletion {
            ShotgunController.shared.placing = false
            ShotgunController.shared.publish()
        })
    }

    private func hide() {
        guard isShown, let panel else { return }
        isShown = false
        typing = false
        setDone(false)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                ? NativeAgentMotion.quickDuration : NativeAgentMotion.settleDuration
            panel.animator().alphaValue = 0
        }, completionHandler: Self.animationCompletion {
            let controller = ShotgunController.shared
            guard !controller.isShown else { return }
            panel.orderOut(nil)
            panel.ignoresMouseEvents = false
            controller.publish()
        })
    }

    private func pillSizeChanged(_ size: CGSize) {
        guard collapsed, let panel, size.width > 0, size.height > 0 else { return }
        let old = panel.frame
        guard abs(old.width - size.width) > 0.5 || abs(old.height - size.height) > 0.5 else { return }
        placing = true
        panel.setFrame(clampToScreen(NSRect(x: old.maxX - size.width, y: old.minY,
                                            width: size.width, height: size.height),
                                     screen: panel.screen), display: true)
        placing = false
        publish()
    }

    private func savedPair(_ key: String) -> (Double, Double)? {
        guard let saved = UserDefaults.standard.string(forKey: key) else { return nil }
        let parts = saved.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let first = Double(parts[0]), first.isFinite,
              let second = Double(parts[1]), second.isFinite else { return nil }
        return (first, second)
    }

    private func savedSize() -> NSSize {
        guard let (width, height) = savedPair(Self.sizeKey) else { return Self.defaultSize }
        return NSSize(
            width: min(max(width, ShotgunPanel.minSize.width), ShotgunPanel.maxSize.width),
            height: min(max(height, ShotgunPanel.minSize.height), ShotgunPanel.maxSize.height)
        )
    }

    private func placedFrame() -> NSRect {
        let size = savedSize()
        if let (x, y) = savedPair(Self.cornerKey) {
            let saved = NSRect(x: x - size.width, y: y, width: size.width, height: size.height)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(NSPoint(x: x - 1, y: y + 1)) }) {
                return clampToScreen(saved, screen: screen)
            }
        }
        let screen = drivenScreen()
        let visible = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
            .insetBy(dx: Self.margin, dy: Self.margin)
        return clampToScreen(NSRect(x: visible.maxX - size.width, y: visible.minY,
                                    width: size.width, height: size.height), screen: screen)
    }

    private func drivenScreen() -> NSScreen? {
        if let point = lastAgentPoint {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let cocoa = NSPoint(x: point.x, y: primaryHeight - point.y)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(cocoa) }) { return screen }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func clampToScreen(_ frame: NSRect, screen: NSScreen?) -> NSRect {
        guard let visible = (screen ?? drivenScreen())?.visibleFrame.insetBy(dx: Self.margin, dy: Self.margin),
              visible.width > 0, visible.height > 0 else { return frame }
        return WindowFrame.fit(frame, in: visible)
    }

    private static func composerRect(in frame: NSRect) -> NSRect {
        NSRect(x: frame.midX - defaultSize.width / 2, y: frame.minY + 24, width: defaultSize.width, height: 120)
    }

    static func mainWindow() -> NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.contains(ApplicationLifetime.mainSceneID) == true }
    }

    private func publish() {
        let shown = panel.flatMap { isShown || $0.isVisible ? $0 : nil }
        RendererProtection.shared.publishShotgun(window: shown)
    }

    func connect(client: PipeFaceClient) {
        RendererProtection.shared.connect(client: client)
        publish()
    }

    func synchronizeProtection() async throws {
        publish()
        try await RendererProtection.shared.publishAndWait()
    }

    func preparePointer(operation: UUID, at point: CGPoint, driver: DriverIdentity?) throws {
        if let driver { self.driver = driver }
        try RendererProtection.shared.preparePointer(operation: operation, at: point)
    }

    func disconnect() {
        turnChanges?.cancel()
        turnChanges = nil
        stepAsideInFlight?.task.cancel()
        stepAsideInFlight = nil
        stepAsideWork.removeAll()
        displacedMainWork = nil
        RendererProtection.shared.disconnect()
        panel?.ignoresMouseEvents = false
        agentPointer.close()
        agentMark.close()
        let main = yieldHiddenMain()
        main?.alphaValue = 1
        main?.orderFront(nil)
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        appModel = nil
    }


    func windowDidMove(_ notification: Notification) {
        rememberFrame()
        publish()
    }

    func windowDidResize(_ notification: Notification) {
        rememberFrame()
        publish()
    }

    private func rememberFrame() {
        guard let panel, !placing, !collapsed else { return }
        let frame = panel.frame
        let corner = "\(frame.maxX),\(frame.minY)"
        let size = "\(frame.width),\(frame.height)"
        if UserDefaults.standard.string(forKey: Self.cornerKey) != corner { UserDefaults.standard.set(corner, forKey: Self.cornerKey) }
        if UserDefaults.standard.string(forKey: Self.sizeKey) != size { UserDefaults.standard.set(size, forKey: Self.sizeKey) }
    }

    func windowDidBecomeKey(_ notification: Notification) { publish() }
    func windowDidResignKey(_ notification: Notification) { publish() }
}
