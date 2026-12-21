// Blueprint: | `HUDMotion.swift` | `HUDMotion`: the one motion every HUD pane shares: arriving and leaving in place (fade and a 0.97 scale on the glide spring, a plain fade under Reduce Motion, ordered out only after, a leaving pane's destinations in place closed before it goes; a quiet arrival ordered in behind its level, raising nothing; the same animator unfolding the places out of the presence card and folding them back, a cross-fade under Reduce Motion), the places' 0.3 s hold grace, hold, lift, magnet, ghost, haptic, a drop telling the pane the edge it now rests on, spring settle on the shared settle values, a size change eased on a still stage (staged once over its whole reach; a glide retargeted mid-flight keeps its animator and stage and carries its speed into the new target, its drawn frame kept inside the stage, so a pane following its growing drawing flows rather than steps), chat and page resize |

import AppKit
import Observation
import QuartzCore
import SwiftUI

@MainActor
@Observable
final class HUDMotionLock {
    var locked = false
}

@MainActor
enum HUDMotion {
    static let holdDuration: TimeInterval = 1.0
    static let holdGrace: TimeInterval = 0.3
    static let slop: CGFloat = 8
    static let snapZone: CGFloat = 44
    static let lean: CGFloat = 0.35

    static let lock = HUDMotionLock()
    static var locked: Bool {
        get { lock.locked }
        set { lock.locked = newValue }
    }

    static var onSettle: (@MainActor (HUDPane, NSRect, Set<NSRectEdge>) -> Void)?

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static let glide = Spring.smooth(duration: NativeAgentMotion.springDuration)
    static let arrivalScale: CGFloat = 0.97
    static let liftScale: CGFloat = 1.03
    static let flush: CGFloat = 0.5
    static let settleRest: Double = 0.25
    static let springLimit: TimeInterval = 1.5
    static let presenceRest: Double = 0.005

    static let ghostFill: Double = 0.10
    static let ghostLine: Double = 0.9
    static let ghostStroke = StrokeStyle(lineWidth: 2, dash: [8, 6])

    static func scale(at amount: CGFloat) -> CGFloat {
        reduceMotion ? 1 : arrivalScale + (1 - arrivalScale) * amount
    }

    private static var animators: [ObjectIdentifier: HUDFrameAnimator] = [:]
    private static var presences: [ObjectIdentifier: HUDPresenceAnimator] = [:]

    static func destination(_ panel: HUDPanel) -> NSRect? { animators[ObjectIdentifier(panel)]?.to }

    static func gliding(_ panel: HUDPanel) -> Bool { animators[ObjectIdentifier(panel)]?.glides == true }

    static func leaving(_ panel: HUDPanel) -> Bool { presences[ObjectIdentifier(panel)]?.to == 0 }

    static func arrive(_ panel: HUDPanel, quietly: Bool = false) {
        if !panel.isVisible { panel.setPresence(0, scale: scale(at: 0)) }
        if !quietly { panel.orderFrontRegardless() } else if !panel.isVisible { panel.orderBack(nil) }
        guard presences[ObjectIdentifier(panel)]?.to != 1, panel.presence < 1 || leaving(panel) else { return }
        present(panel, to: 1, then: nil)
    }

    static func depart(_ panel: HUDPanel, then done: @escaping @MainActor () -> Void) {
        HUDController.shared.departing(panel.pane)
        stopSettling(panel)
        HUDDrag.drop(panel)
        if !panel.ignoresMouseEvents {
            panel.ignoresMouseEvents = true
            if !panel.isResizing { NSCursor.arrow.set() }
        }
        present(panel, to: 0, then: done)
    }

    private static func present(_ panel: HUDPanel, to target: CGFloat, then done: (@MainActor () -> Void)?) {
        let key = ObjectIdentifier(panel)
        presences.removeValue(forKey: key)?.cancel()
        let finish: @MainActor () -> Void = {
            presences.removeValue(forKey: key)
            panel.setPresence(target, scale: scale(at: target))
            done?()
        }
        guard panel.isVisible, panel.presence != target else { return finish() }
        let animator = HUDPresenceAnimator(panel: panel, to: target, completion: finish)
        presences[key] = animator
        animator.start()
    }

    static func stopSettling(_ panel: HUDPanel) {
        animators.removeValue(forKey: ObjectIdentifier(panel))?.cancel()
    }

    static func settle(_ panel: HUDPanel, to target: NSRect, edges: Set<NSRectEdge>, curve: HUDFrameAnimator.Curve, stage: NSRect? = nil) {
        let key = ObjectIdentifier(panel)
        let finish: @MainActor () -> Void = { [weak panel] in
            animators.removeValue(forKey: key)
            guard let panel else { return }
            panel.setFrame(target, display: true)
            panel.snappedEdges = edges
            onSettle?(panel.pane, target, edges)
        }
        if case .glide = curve, !reduceMotion, animators[key]?.retarget(to: target, completion: finish) == true { return }
        stopSettling(panel)
        guard !reduceMotion, panel.frame != target else { return finish() }
        let animator = HUDFrameAnimator(panel: panel, to: target, curve: curve, stage: stage, completion: finish)
        animators[key] = animator
        animator.start()
    }

    static func visibleFrame(at point: NSPoint, for window: NSWindow) -> NSRect? {
        (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? window.screen ?? NSScreen.main)?.visibleFrame
    }

    static func magnet(_ raw: NSRect, in visible: NSRect) -> (target: NSRect, edges: Set<NSRectEdge>) {
        var target = raw
        var edges = Set<NSRectEdge>()
        if raw.minX - visible.minX < snapZone {
            target.origin.x = visible.minX
            edges.insert(.minX)
        } else if visible.maxX - raw.maxX < snapZone {
            target.origin.x = visible.maxX - raw.width
            edges.insert(.maxX)
        }
        if visible.maxY - raw.maxY < snapZone {
            target.origin.y = visible.maxY - raw.height
            edges.insert(.maxY)
        } else if raw.minY - visible.minY < snapZone {
            target.origin.y = visible.minY
            edges.insert(.minY)
        }
        return (DetachedChatFramePlacement.clamp(target, within: visible), edges)
    }

    static func flushEdges(_ frame: NSRect, in visible: NSRect) -> Set<NSRectEdge> {
        var edges = Set<NSRectEdge>()
        if abs(frame.minX - visible.minX) < flush { edges.insert(.minX) }
        if abs(frame.maxX - visible.maxX) < flush { edges.insert(.maxX) }
        if abs(frame.minY - visible.minY) < flush { edges.insert(.minY) }
        if abs(frame.maxY - visible.maxY) < flush { edges.insert(.maxY) }
        return edges
    }

    static func mix(_ a: NSRect, _ b: NSRect, _ t: CGFloat) -> NSRect {
        NSRect(x: a.minX + (b.minX - a.minX) * t,
               y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t,
               height: a.height + (b.height - a.height) * t)
    }
}

extension View {
    func hudGrip() -> some View {
        background(HUDGripReader())
    }
}

private struct HUDGripReader: NSViewRepresentable {
    func makeNSView(context: Context) -> HUDGripView { HUDGripView() }

    func updateNSView(_ nsView: HUDGripView, context: Context) {
    }

    static func dismantleNSView(_ nsView: HUDGripView, coordinator: ()) {
        nsView.teardown()
    }
}

final class HUDGripView: NSView {
    private var monitor: Any?
    private var drag: HUDDrag?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        teardown()
        guard window is HUDPanel else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    func teardown() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        drag?.cancel()
        drag = nil
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let panel = window as? HUDPanel, event.window === panel else { return event }
        switch event.type {
        case .leftMouseDown:
            drag?.cancel()
            drag = nil
            let resizes = HUDPanel.resizable(panel.pane) && !panel.sides(at: event.locationInWindow).isEmpty
            if !HUDMotion.locked, !resizes, bounds.contains(convert(event.locationInWindow, from: nil)) {
                drag = HUDDrag(panel: panel)
            }
            return event
        case .leftMouseDragged:
            guard let drag else { return event }
            switch drag.moved() {
            case .pending: return event
            case .cancelled:
                self.drag = nil
                return event
            case .moving: return Self.away(event)
            }
        case .leftMouseUp:
            guard let drag else { return event }
            self.drag = nil
            return drag.release() ? Self.away(event) : event
        default:
            return event
        }
    }

    private static func away(_ event: NSEvent) -> NSEvent? {
        NSEvent.mouseEvent(with: event.type,
                           location: NSPoint(x: -100_000, y: -100_000),
                           modifierFlags: event.modifierFlags,
                           timestamp: event.timestamp,
                           windowNumber: event.windowNumber,
                           context: nil,
                           eventNumber: event.eventNumber,
                           clickCount: event.clickCount,
                           pressure: event.type == .leftMouseUp ? 0 : event.pressure)
    }
}

@MainActor
final class HUDDrag {
    enum Step { case pending, cancelled, moving }
    private enum Phase { case holding, armed, done }

    private static weak var lifted: HUDDrag?
    static func buttonsUp() {
        _ = lifted?.release()
        lifted = nil
    }

    static func drop(_ panel: HUDPanel) {
        guard let drag = lifted, drag.panel === panel else { return }
        drag.cancel()
        lifted = nil
    }

    private weak var panel: HUDPanel?
    private let pressPoint: NSPoint
    private var phase = Phase.holding
    private var timer: Timer?
    private var armPoint = NSPoint.zero
    private var armFrame = NSRect.zero
    private var raw = NSRect.zero
    private var ticked = false

    init(panel: HUDPanel) {
        self.panel = panel
        pressPoint = NSEvent.mouseLocation
        let timer = Timer(timeInterval: HUDMotion.holdDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.arm() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func arm() {
        timer = nil
        guard phase == .holding, let panel, !HUDMotion.locked, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        phase = .armed
        HUDMotion.stopSettling(panel)
        armPoint = NSEvent.mouseLocation
        armFrame = panel.frame
        raw = armFrame
        panel.lift.armed = true
        Self.lifted = self
    }

    func moved() -> Step {
        let point = NSEvent.mouseLocation
        switch phase {
        case .done:
            return .moving
        case .holding:
            guard hypot(point.x - pressPoint.x, point.y - pressPoint.y) > HUDMotion.slop else { return .pending }
            arm()
            guard phase == .armed else { return .cancelled }
            armPoint = pressPoint
        case .armed:
            break
        }
        guard let panel else { return .moving }
        if HUDMotion.locked {
            _ = release()
            return .moving
        }
        raw = armFrame.offsetBy(dx: point.x - armPoint.x, dy: point.y - armPoint.y)
        guard let visible = HUDMotion.visibleFrame(at: point, for: panel) else {
            panel.setFrame(raw, display: true)
            return .moving
        }
        let magnet = HUDMotion.magnet(raw, in: visible)
        var shown = raw
        if magnet.edges.isEmpty {
            HUDGhost.hide()
        } else {
            if !ticked {
                ticked = true
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            HUDGhost.show(at: magnet.target)
            if !HUDMotion.reduceMotion { shown = HUDMotion.mix(raw, magnet.target, HUDMotion.lean) }
        }
        panel.setFrame(shown, display: true)
        return .moving
    }

    func release() -> Bool {
        timer?.invalidate()
        timer = nil
        switch phase {
        case .holding: return false
        case .done: return true
        case .armed: break
        }
        phase = .done
        HUDGhost.hide()
        guard let panel else { return true }
        panel.lift.armed = false
        panel.handled = true
        let point = NSEvent.mouseLocation
        guard let visible = HUDMotion.visibleFrame(at: point, for: panel) else { return true }
        let magnet = HUDMotion.magnet(raw, in: visible)
        if magnet.edges.isEmpty {
            let target = DetachedChatFramePlacement.clamp(raw, within: visible)
            let edges = HUDMotion.flushEdges(target, in: visible)
            panel.rest(on: edges)
            HUDMotion.settle(panel, to: target, edges: edges, curve: .easeOut(NativeAgentMotion.settleDuration))
        } else {
            panel.rest(on: magnet.edges)
            HUDMotion.settle(panel, to: magnet.target, edges: magnet.edges, curve: .spring)
        }
        return true
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        if phase == .armed {
            HUDGhost.hide()
            panel?.lift.armed = false
        }
        phase = .done
    }
}

@MainActor
final class HUDFrameAnimator: NSObject {
    enum Curve {
        case spring
        case glide
        case easeOut(TimeInterval)
    }

    private static let response = NativeAgentMotion.settleSpringResponse
    private static let damping = NativeAgentMotion.settleSpringDamping

    private weak var panel: HUDPanel?
    private var from: NSRect
    private(set) var to: NSRect
    private let curve: Curve
    private var distance: Double
    private var launch: Double
    private let stage: NSRect
    private var staged: Bool
    private var completion: @MainActor () -> Void
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?

    var glides: Bool {
        if case .glide = curve { return true }
        return false
    }

    init(panel: HUDPanel, to: NSRect, curve: Curve, stage: NSRect? = nil, completion: @escaping @MainActor () -> Void) {
        self.panel = panel
        from = panel.frame
        self.to = to
        self.curve = curve
        launch = 0
        distance = HUDFrameAnimator.distance(panel.frame, to)
        self.stage = (stage ?? to).union(panel.frame).union(to)
        staged = HUDPanel.resizable(panel.pane) && panel.frame.size != to.size
        self.completion = completion
    }

    private static func distance(_ from: NSRect, _ to: NSRect) -> Double {
        Double(max(abs(to.minX - from.minX), abs(to.minY - from.minY), abs(to.width - from.width), abs(to.height - from.height)))
    }

    func start() {
        guard let panel else { return }
        if staged { panel.stage(on: stage) }
        let link = panel.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func retarget(to target: NSRect, completion: @escaping @MainActor () -> Void) -> Bool {
        guard glides, link != nil, let panel, !staged || stage.contains(target) else { return false }
        let now = panel.paneFrame
        launch = carried(toward: target)
        from = now
        to = target
        distance = Self.distance(now, target)
        startTime = nil
        self.completion = completion
        return true
    }

    private func carried(toward target: NSRect) -> Double {
        guard glides, let panel else { return 0 }
        let time = startTime.map { CACurrentMediaTime() - $0 } ?? 0
        let speed = HUDMotion.glide.velocity(target: 1.0, initialVelocity: launch, time: time)
        let now = panel.paneFrame
        let span = Double(target.height - now.height)
        guard abs(span) >= 1 else { return 0 }
        return speed * Double(to.height - from.height) / span
    }

    func cancel() {
        link?.invalidate()
        link = nil
        guard staged else { return }
        staged = false
        panel?.unstage()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let panel else { return cancel() }
        let start = startTime ?? link.timestamp
        startTime = start
        let t = link.targetTimestamp - start
        let progress: Double
        let done: Bool
        switch curve {
        case .easeOut(let duration):
            let u = min(t / max(duration, 0.001), 1)
            progress = 1 - pow(1 - u, 3)
            done = u >= 1
        case .glide:
            progress = HUDMotion.glide.value(target: 1.0, initialVelocity: launch, time: t)
            done = abs(1 - progress) * distance < HUDMotion.settleRest || t >= HUDMotion.glide.settlingDuration
        case .spring:
            let omega = 2 * Double.pi / Self.response
            let decay = Self.damping * omega
            let damped = omega * (1 - Self.damping * Self.damping).squareRoot()
            let envelope = exp(-decay * t)
            progress = 1 - envelope * (cos(damped * t) + decay / damped * sin(damped * t))
            done = envelope * (1 + decay / damped) * distance < HUDMotion.settleRest || t > HUDMotion.springLimit
        }
        let frame = done ? to : HUDMotion.mix(from, to, CGFloat(progress))
        if staged { panel.stagePane(frame.intersection(stage)) } else if !done { panel.setFrame(frame, display: true) }
        guard done else { return }
        cancel()
        completion()
    }
}

@MainActor
final class HUDPresenceAnimator: NSObject {
    private let window: NSWindow
    private let from: CGFloat
    let to: CGFloat
    private let reduced: Bool
    private let apply: @MainActor (CGFloat) -> Void
    private let completion: @MainActor () -> Void
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?

    init(on window: NSWindow, from: CGFloat, to: CGFloat, apply: @escaping @MainActor (CGFloat) -> Void,
         completion: @escaping @MainActor () -> Void) {
        self.window = window
        self.from = from
        self.to = to
        reduced = HUDMotion.reduceMotion
        self.apply = apply
        self.completion = completion
    }

    convenience init(panel: HUDPanel, to: CGFloat, completion: @escaping @MainActor () -> Void) {
        self.init(on: panel, from: panel.presence, to: to, apply: { panel.setPresence($0, scale: HUDMotion.scale(at: $0)) },
                  completion: completion)
    }

    func start() {
        let link = window.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func cancel() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        let start = startTime ?? link.timestamp
        startTime = start
        let t = link.targetTimestamp - start
        let fade = NativeAgentMotion.standardDuration
        let progress: Double = reduced ? UnitCurve.easeOut.value(at: min(t / fade, 1)) : HUDMotion.glide.value(target: 1.0, time: t)
        let done = reduced ? t >= fade : 1 - progress < HUDMotion.presenceRest || t >= HUDMotion.glide.settlingDuration
        guard !done else {
            cancel()
            return completion()
        }
        apply(from + (to - from) * CGFloat(progress))
    }
}

@MainActor
enum HUDGhost {
    private static var panel: NSPanel?
    static var window: NSWindow? { panel }

    static func show(at frame: NSRect) {
        let ghost = panel ?? make()
        if ghost.frame != frame { ghost.setFrame(frame, display: true) }
        if !ghost.isVisible { ghost.orderFrontRegardless() }
    }

    static func hide() {
        panel?.orderOut(nil)
    }

    private static func make() -> NSPanel {
        let ghost = NSPanel(contentRect: .zero,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        ghost.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        ghost.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        ghost.ignoresMouseEvents = true
        ghost.hidesOnDeactivate = false
        ghost.isReleasedWhenClosed = false
        ghost.backgroundColor = .clear
        ghost.isOpaque = false
        ghost.hasShadow = false
        ghost.animationBehavior = .none
        ghost.sharingType = .readOnly
        let host = NSHostingView(rootView: HUDGhostView())
        host.sizingOptions = []
        ghost.contentView = host
        panel = ghost
        return ghost
    }
}

private struct HUDGhostView: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous)
        shape.fill(Color.white.opacity(HUDMotion.ghostFill))
            .overlay(shape.strokeBorder(Color.white.opacity(HUDMotion.ghostLine), style: HUDMotion.ghostStroke).hudInk())
            .padding(HUDPanel.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }
}

struct HUDResizeSides: OptionSet, Sendable {
    let rawValue: Int
    static let left = HUDResizeSides(rawValue: 1), right = HUDResizeSides(rawValue: 2)
    static let top = HUDResizeSides(rawValue: 4), bottom = HUDResizeSides(rawValue: 8)
}

extension HUDResizeSides {
    var cursor: NSCursor {
        let position: NSCursor.FrameResizePosition = switch self {
        case [.top, .left]: .topLeft
        case [.top, .right]: .topRight
        case [.bottom, .left]: .bottomLeft
        case [.bottom, .right]: .bottomRight
        case .top: .top
        case .bottom: .bottom
        case .left: .left
        default: .right
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }
}

extension HUDMotion {
    static func resized(_ start: NSRect, sides: HUDResizeSides, dx: CGFloat, dy: CGFloat, visible: NSRect, least: NSSize) -> NSRect {
        let minWidth = least.width + 2 * HUDPanel.margin
        let minHeight = least.height + 2 * HUDPanel.margin
        var frame = start
        if sides.contains(.right) {
            frame.size.width = min(max(minWidth, start.width + dx), max(minWidth, visible.maxX - start.minX))
        } else if sides.contains(.left) {
            frame.size.width = min(max(minWidth, start.width - dx), max(minWidth, start.maxX - visible.minX))
            frame.origin.x = start.maxX - frame.width
        }
        if sides.contains(.top) {
            frame.size.height = min(max(minHeight, start.height + dy), max(minHeight, visible.maxY - start.minY))
        } else if sides.contains(.bottom) {
            frame.size.height = min(max(minHeight, start.height - dy), max(minHeight, start.maxY - visible.minY))
            frame.origin.y = start.maxY - frame.height
        }
        return frame
    }
}
