// Blueprint: | `HUDMotion.swift` | `HUDMotion`: the one motion every HUD pane shares, releasing a presentation read when arrival and unfolding finish or the panel leaves, its springs and scales in `NativeAgentMotion`: arriving and leaving in place (arriving, a fade and a scale that lands just past its size; leaving, the same on the glide; the chat instead growing from the side of its pane nearest the card and going back into it; a plain fade under Reduce Motion, ordered out only after), a new pane waiting unseen while it is measured (`wait`), folding to an orb and back (`fold`: the pane's drawing shrinks into its own corner as the orb comes up, its window then only as big as the orb; back, the window whole at once and the drawing springing out of the orb), the magnet, which fits the size as well as the origin and keeps the point under the hand, and settling to a frame (a size change eased on a still stage, staged once over its whole reach; a glide retargeted mid-flight keeps its animator and stage and carries its speed, but one that was only moving and is given another size begins again on a stage; a glide to another display handed over there with a short fade, `handOver`, never through a stage as wide as both), telling the controller when a pane has landed or arrived; the same animator unfolds the places out of the presence card and folds them back |

import AppKit
import NativeAgentShared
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

    static var onLanding: (@MainActor (HUDPanel) -> Void)?

    static var reduceMotion: Bool { NativeAgentMotion.reducesMotion }

    static let flush: CGFloat = 0.5
    static let settleRest: Double = 0.25
    static let springLimit: TimeInterval = 1.5
    static let presenceRest: Double = 0.005
    static let presenceDrift: Double = 0.1

    static let ghostFill: Double = 0.10
    static let ghostLine: Double = 0.9
    static let ghostStroke = StrokeStyle(lineWidth: 2, dash: [8, 6])

    static func scale(at amount: CGFloat, of panel: HUDPanel) -> CGFloat {
        let least = panel.lift.anchor == nil ? NativeAgentMotion.hudArrivalScale : NativeAgentMotion.hudCardScale
        return reduceMotion ? 1 : least + (1 - least) * amount
    }

    private static var animators: [ObjectIdentifier: HUDFrameAnimator] = [:]
    private static var presences: [ObjectIdentifier: HUDPresenceAnimator] = [:]
    private static var folds: [ObjectIdentifier: (animator: HUDPresenceAnimator, to: NSRect, land: @MainActor () -> Void)] = [:]

    static func destination(_ panel: HUDPanel) -> NSRect? {
        let key = ObjectIdentifier(panel)
        return folds[key]?.to ?? animators[key]?.to
    }

    static func gliding(_ panel: HUDPanel) -> Bool { animators[ObjectIdentifier(panel)]?.glides == true }

    static func leaving(_ panel: HUDPanel) -> Bool { presences[ObjectIdentifier(panel)]?.to == 0 }

    static func arrival(_ panel: HUDPanel) -> ScopedWaiter? {
        let key = ObjectIdentifier(panel)
        guard presences[key]?.to == 1 || folds[key] != nil && !panel.lift.away else { return nil }
        if panel.arrival == nil { panel.arrival = ScopedWaiter() }
        return panel.arrival
    }

    private static func arrived(_ panel: HUDPanel) {
        if panel.arrival != nil, arrival(panel) == nil {
            panel.arrival?.resume()
            panel.arrival = nil
        }
        onLanding?(panel)
    }

    static func wait(_ panel: HUDPanel) {
        panel.setPresence(0, scale: scale(at: 0, of: panel))
        panel.orderBack(nil)
    }

    static func arrive(_ panel: HUDPanel, order: () -> Void) {
        let behind = !WindowSuccession.shared.seated
        if !panel.isVisible { panel.setPresence(behind ? 1 : 0, scale: scale(at: behind ? 1 : 0, of: panel)) }
        order()
        guard presences[ObjectIdentifier(panel)]?.to != 1, behind || panel.presence < 1 || leaving(panel) else { return }
        present(panel, to: 1, then: nil)
    }

    static func depart(_ panel: HUDPanel, then done: @escaping @MainActor () -> Void) {
        endFolding(panel)
        stopSettling(panel)
        panel.dropHand()
        ViewCarry.parted(panel)
        if !panel.ignoresMouseEvents {
            panel.ignoresMouseEvents = true
            if !panel.isResizing { NSCursor.arrow.set() }
        }
        panel.arrival?.resume()
        panel.arrival = nil
        present(panel, to: 0, then: done)
    }

    private static func present(_ panel: HUDPanel, to target: CGFloat, then done: (@MainActor () -> Void)?) {
        let key = ObjectIdentifier(panel)
        presences.removeValue(forKey: key)?.cancel()
        let finish: @MainActor () -> Void = {
            presences.removeValue(forKey: key)
            panel.setPresence(target, scale: scale(at: target, of: panel))
            done?()
            if target == 1 { arrived(panel) }
        }
        guard panel.isVisible, panel.presence != target else { return finish() }
        let spring = target == 1 && panel.lift.anchor == nil ? NativeAgentMotion.hudArrival : NativeAgentMotion.hudGlide
        let animator = HUDPresenceAnimator(on: panel, moving: .appear, from: panel.presence, to: target, spring: spring,
                                           apply: { panel.setPresence(min($0, 1), scale: scale(at: $0, of: panel)) }, completion: finish)
        presences[key] = animator
        animator.start()
    }

    static func fold(_ panel: HUDPanel, away: Bool, to target: NSRect) {
        let key = ObjectIdentifier(panel)
        endFolding(panel)
        stopSettling(panel)
        let lift = panel.lift, whole = away ? panel.paneFrame : target, orb = away ? target : panel.paneFrame
        if orb.width < whole.width { lift.corner = UnitPoint(x: orb.midX < whole.midX ? 0 : 1, y: orb.midY < whole.midY ? 1 : 0) }
        lift.held = whole.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin).size
        lift.away = away
        lift.folded = false
        panel.touchRect = nil
        if !away { panel.setFrame(whole, display: true) }
        let finish: @MainActor () -> Void = {
            let target = endFolding(panel) ?? target
            lift.fold = away ? 1 : 0
            lift.folded = away
            if !away { lift.held = nil }
            panel.settleLayout()
            if panel.frame != target { panel.setFrame(target, display: true) }
            arrived(panel)
        }
        guard panel.isVisible, panel.presence > 0 else { return finish() }
        let animator = HUDPresenceAnimator(on: panel, moving: .fold, from: lift.fold, to: away ? 1 : 0,
                                           spring: away ? NativeAgentMotion.hudGlide : NativeAgentMotion.hudArrival,
                                           apply: { lift.fold = $0 }, completion: finish)
        folds[key] = (animator, target, finish)
        animator.start()
        HUDTouch.shared.sense()
    }

    @discardableResult
    private static func endFolding(_ panel: HUDPanel) -> NSRect? {
        guard let fold = folds.removeValue(forKey: ObjectIdentifier(panel)) else { return nil }
        fold.animator.cancel()
        return fold.to
    }

    static func stopSettling(_ panel: HUDPanel) {
        folds[ObjectIdentifier(panel)]?.land()
        animators.removeValue(forKey: ObjectIdentifier(panel))?.cancel()
    }

    static func settle(_ panel: HUDPanel, to target: NSRect, curve: HUDFrameAnimator.Curve, stage: NSRect? = nil) {
        let key = ObjectIdentifier(panel)
        if folds[key] != nil {
            folds[key]?.to = target
            return
        }
        let finish: @MainActor () -> Void = { [weak panel] in
            animators.removeValue(forKey: key)
            guard let panel else { return }
            if panel.frame != target { panel.setFrame(target, display: true) }
            onLanding?(panel)
        }
        var curve = curve
        if case .glide = curve {
            if HUDController.screen(containing: panel.paneFrame) !== HUDController.screen(containing: target) { curve = .handOver }
            else if !reduceMotion, animators[key]?.retarget(to: target, completion: finish) == true { return }
        }
        stopSettling(panel)
        let hands = if case .handOver = curve { true } else { false }
        guard panel.presence > 0, panel.frame != target, hands || !reduceMotion else { return finish() }
        let animator = HUDFrameAnimator(panel: panel, to: target, curve: curve, stage: stage, completion: finish)
        animators[key] = animator
        animator.start()
    }

    static func visibleFrame(at point: NSPoint, for window: NSWindow) -> NSRect? {
        (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? window.screen ?? NSScreen.main)?.visibleFrame
    }

    static func magnet(_ raw: NSRect, at point: NSPoint, in visible: NSRect) -> (target: NSRect, edges: Set<NSRectEdge>) {
        let width = min(raw.width, visible.width), height = min(raw.height, visible.height)
        let fitted = NSRect(x: raw.width > 0 ? point.x - (point.x - raw.minX) * width / raw.width : raw.minX, y: raw.maxY - height,
                            width: width, height: height)
        var target = fitted
        var edges = Set<NSRectEdge>()
        if fitted.minX - visible.minX < snapZone {
            target.origin.x = visible.minX
            edges.insert(.minX)
        } else if visible.maxX - fitted.maxX < snapZone {
            target.origin.x = visible.maxX - width
            edges.insert(.maxX)
        }
        if visible.maxY - fitted.maxY < snapZone {
            target.origin.y = visible.maxY - height
            edges.insert(.maxY)
        } else if fitted.minY - visible.minY < snapZone {
            target.origin.y = visible.minY
            edges.insert(.minY)
        }
        return (WindowFrame.fit(target, in: visible), edges)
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

@MainActor
final class HUDFrameAnimator: NSObject {
    enum Curve {
        case spring
        case glide
        case handOver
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

    var glides: Bool { if case .glide = curve { true } else { false } }
    private var handsOver: Bool { if case .handOver = curve { true } else { false } }

    init(panel: HUDPanel, to: NSRect, curve: Curve, stage: NSRect? = nil, completion: @escaping @MainActor () -> Void) {
        self.panel = panel
        from = panel.frame
        self.to = to
        self.curve = curve
        self.completion = completion
        launch = 0
        distance = HUDFrameAnimator.distance(panel.frame, to)
        self.stage = (stage ?? to).union(panel.frame).union(to)
        staged = false
        super.init()
        staged = !handsOver && HUDPanel.resizable(panel.pane) && panel.frame.size != to.size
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
        guard glides, link != nil, let panel, staged ? stage.contains(target) : target.size == to.size || !HUDPanel.resizable(panel.pane) else { return false }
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
        let speed = NativeAgentMotion.hudGlide.velocity(target: 1.0, initialVelocity: launch, time: time)
        let now = panel.paneFrame
        let span = Double(target.height - now.height)
        guard abs(span) >= 1 else { return 0 }
        return speed * Double(to.height - from.height) / span
    }

    func cancel() {
        link?.invalidate()
        link = nil
        if handsOver, let panel { panel.alphaValue = panel.presence }
        guard staged else { return }
        staged = false
        panel?.unstage()
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let panel else { return cancel() }
        FaceLinkLog.moves(.glide)
        let start = startTime ?? link.timestamp
        startTime = start
        let t = link.targetTimestamp - start
        let progress: Double
        let done: Bool
        switch curve {
        case .handOver:
            let half = NativeAgentMotion.quickDuration
            if t >= half, panel.frame != to { panel.setFrame(to, display: true) }
            panel.alphaValue = panel.presence * CGFloat(min(abs(t - half) / half, 1))
            guard t >= 2 * half else { return }
            cancel()
            return completion()
        case .easeOut(let duration):
            let u = min(t / max(duration, 0.001), 1)
            progress = 1 - pow(1 - u, 3)
            done = u >= 1
        case .glide:
            progress = NativeAgentMotion.hudGlide.value(target: 1.0, initialVelocity: launch, time: t)
            done = abs(1 - progress) * distance < HUDMotion.settleRest || t >= NativeAgentMotion.hudGlide.settlingDuration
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
    private let moving: FaceLinkLog.Moving
    private let from: CGFloat
    let to: CGFloat
    private let spring: Spring
    private let reduced: Bool
    private let apply: @MainActor (CGFloat) -> Void
    private let completion: @MainActor () -> Void
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval?

    init(on window: NSWindow, moving: FaceLinkLog.Moving, from: CGFloat, to: CGFloat, spring: Spring = NativeAgentMotion.hudGlide,
         apply: @escaping @MainActor (CGFloat) -> Void, completion: @escaping @MainActor () -> Void) {
        self.window = window
        self.moving = moving
        self.from = from
        self.to = to
        self.spring = spring
        reduced = HUDMotion.reduceMotion
        self.apply = apply
        self.completion = completion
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
        FaceLinkLog.moves(moving)
        let start = startTime ?? link.timestamp
        startTime = start
        let t = link.targetTimestamp - start
        let fade = NativeAgentMotion.standardDuration
        let progress: Double = reduced ? UnitCurve.easeOut.value(at: min(t / fade, 1)) : spring.value(target: 1.0, time: t)
        let still = abs(1 - progress) < HUDMotion.presenceRest && abs(spring.velocity(target: 1.0, time: t)) < HUDMotion.presenceDrift
        let done = reduced ? t >= fade : still || t >= spring.settlingDuration
        guard !done else {
            cancel()
            return completion()
        }
        apply(from + (to - from) * CGFloat(progress))
    }
}
