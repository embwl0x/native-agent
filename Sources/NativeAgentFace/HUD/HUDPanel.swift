// Blueprint: | `HUDPanel.swift` | `HUDPanel`: one clear-glass panel per HUD pane, the agent's own panes each one by its key; the panes typed in (chat, page, Work, the agent's panes, the command palette) are app windows a click activates, Presence, Views and the orb are non-activating; drawn at the presence (opacity and scale of glass and content) and on the still stage `HUDMotion` steps it through; keeps its pane's real bounds on screen (`paneBounds`, read once per real change of its frame or stage, the same frame reported again by a move, a resize and the frame set ignored) and `HUDTouch`'s cached hit area for it (`touchRect`, cleared with them); tells `HUDTouch` when it is ordered or made key; tells its glass (`HUDGlassFeel`) the pointer in the pane's own coordinates once per display frame while the pointer is within reach or its glass is still lit, except while an edge is held, whether it is shown, and when it is set down (arriving, settling toward a destination, or let go after a lift); a press or key in the page tells the controller the user acted in its peek; it marks itself handled once the user's hand has moved or resized it or acted in its pane, and sized once the user's hand has changed its size (an agent's pane then keeps its height); it holds the drawing its pane last reported (`Drawing`: its natural glass height, the presentation revision it measured and the width it measured at), what keeps its pane from drawing (`issue`, until it reports a height), and whoever awaits a show's settled height (`drawn`, keyed by the revision shown and let go by `drew`: settled once that revision's drawing at the pane's own width has been hugged, or with the plain reason it cannot be: replaced by a newer show: the presentation the pane's slot publishes is the one identity that retires the waits on every other revision, each settled once, drawn or not, and a late ask for a displaced revision answers at once without touching a newer wait, unable to hug, unable to draw, closed or cancelled) and whether it rests on the bottom (`low`, set where it was placed or dropped, never by an automatic resize); its glass wears the HUD's look (`hudCoat`); its hosting root, each time it lays out or a subview is added to it, puts the knob (`HUDScroller`) on every scroll view under it, and lays out again when asked to (`holdScrollers`); the edge resize yields where a showing knob is under the pointer, so the knob is grabbable at the glass's edge and the rest of the edge still resizes |

import AppKit
import NativeAgentShared
import Observation
import SwiftUI

enum HUDPane: Hashable, Sendable {
    case presence, views, chat, page, work
    case orb, palette
    case own(String)

    var key: String {
        switch self {
        case .presence: "presence"
        case .views: "views"
        case .chat: "chat"
        case .page: "page"
        case .work: "work"
        case .orb: "orb"
        case .palette: "palette"
        case .own(let key): key
        }
    }
}

@MainActor protocol HUDLiveResizing: NSView {
    func hudResizeEnded()
}

final class HUDPanel: NSPanel {
    static let margin: CGFloat = 16
    static let chatGlass = NSSize(width: 420, height: 620)
    static func minSize(_ pane: HUDPane) -> NSSize {
        switch pane {
        case .page, .work: NSSize(width: 280, height: 200)
        case .own: NSSize(width: PaneRoom.widths.lowerBound, height: PaneRoom.heights.lowerBound)
        default: NSSize(width: 320, height: 360)
        }
    }
    static func resizable(_ pane: HUDPane) -> Bool {
        switch pane {
        case .chat, .page, .work, .own: true
        default: false
        }
    }

    let pane: HUDPane
    let lift: HUDLift
    let feel: HUDGlassFeel
    private let host: NSView
    var snappedEdges: Set<NSRectEdge> = []
    var handled = false
    var sized = false
    var drawing: Drawing?
    var issue: String?
    private var waits: [Wait] = []
    private var presented: String?
    private var displaced: Set<String> = []
    private(set) var low = false
    private(set) var presence: CGFloat = 1
    private var landing: NSRect?

    func setPresence(_ amount: CGFloat, scale: CGFloat) {
        if presence == 0, amount > 0 { feel.setDown() }
        presence = amount
        alphaValue = amount
        if lift.scale != scale { lift.scale = scale }
    }

    func sense(_ point: NSPoint, pane: NSRect) {
        guard !isResizing else { return }
        let glass = pane.insetBy(dx: Self.margin, dy: Self.margin)
        let near = glass.insetBy(dx: -HUDGlass.approach, dy: -HUDGlass.approach).contains(point)
        let local = convertPoint(fromScreen: point)
        let root = host.convert(host.bounds, to: nil)
        feel.follow(CGPoint(x: local.x - root.minX, y: root.maxY - local.y), near: near)
    }

    struct Drawing: Equatable {
        let glass: CGFloat
        let revision: String?
        let width: CGFloat
    }

    private struct Wait {
        let token: UUID
        let revision: String
        let done: CheckedContinuation<String?, Never>
    }

    func drawn(_ revision: String, checking: () -> Void) async -> String? {
        if displaced.contains(revision) { return Self.replaced }
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                waits.append(Wait(token: token, revision: revision, done: done))
                checking()
            }
        } onCancel: {
            Task { @MainActor in self.end({ $0.token == token }, why: "the call was cancelled") }
        }
    }

    func drew(_ revision: String?, why: String? = nil) {
        end({ $0.revision == revision }, why: why)
    }

    func drew(why: String) {
        end({ _ in true }, why: why)
    }

    static let replaced = "a newer show replaced it before its height settled"

    func present(_ version: String?) {
        guard let version, version != presented else { return }
        if let presented { displaced.insert(presented) }
        presented = version
        end({ $0.revision != version }, why: Self.replaced)
    }

    private func end(_ which: (Wait) -> Bool, why: String?) {
        let ended = waits.filter(which)
        waits.removeAll(where: which)
        ended.forEach { $0.done.resume(returning: why) }
    }

    func rest(on edges: Set<NSRectEdge>) {
        low = edges.contains(.minY) && !edges.contains(.maxY)
    }

    func paneMoved() {
        let next = HUDMotion.destination(self)
        if next != landing {
            landing = next
            if next != nil { feel.setDown() }
        }
        let now = paneFrame
        guard now != bounded else { return }
        bounded = now
        touchRect = nil
        HUDTouch.shared.sense()
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        paneMoved()
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        feel.show(isVisible)
        HUDTouch.shared.reordered()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        feel.show(false)
        HUDTouch.shared.reordered()
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        HUDTouch.shared.reordered()
    }

    override func becomeKey() {
        super.becomeKey()
        HUDTouch.shared.reordered()
    }

    init(pane: HUDPane, content: some View, size given: NSSize? = nil) {
        let feel = HUDGlassFeel()
        let lift = HUDLift(feel: feel)
        self.pane = pane
        self.lift = lift
        self.feel = feel
        let host = HUDHostingView(rootView: HUDPaneRoot(pane: pane, lift: lift, feel: feel, content: content))
        self.host = host
        let size: NSSize = given ?? (pane == .chat
            ? NSSize(width: Self.chatGlass.width + 2 * Self.margin, height: Self.chatGlass.height + 2 * Self.margin)
            : host.fittingSize)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: Self.typed(pane) ? [.borderless] : [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        if Self.resizable(pane) {
            host.sizingOptions = []
            contentView = HUDPaneContainer(host: host, size: size)
        } else {
            contentView = host
        }
        let name = switch pane {
        case .chat: "Chat"
        case .presence: "Places"
        case .views: "View"
        case .page: "Page"
        case .work: "Work"
        case .orb: "Chat, folded"
        case .palette: "Command palette"
        case .own: "Pane"
        }
        setAccessibilityTitle(name)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        autorecalculatesKeyViewLoop = false
        appearance = NSAppearance(named: .vibrantDark)
        sharingType = .readOnly
        ignoresMouseEvents = true
    }

    private static func typed(_ pane: HUDPane) -> Bool { resizable(pane) || pane == .palette }
    override var canBecomeKey: Bool { Self.typed(pane) }

    private var resigning = false
    override func resignKey() {
        resigning = Self.typed(pane)
        defer { resigning = false }
        super.resignKey()
    }
    override func endEditing(for object: Any?) {
        if resigning { return }
        super.endEditing(for: object)
    }

    private static let edgeGrab: CGFloat = 9, cornerGrab: CGFloat = 22
    private var resize: (sides: HUDResizeSides, point: NSPoint, frame: NSRect, visible: NSRect)?
    var isResizing: Bool { resize != nil }

    var paneRect: NSRect { (contentView as? HUDPaneContainer)?.paneRect ?? NSRect(origin: .zero, size: frame.size) }

    var paneFrame: NSRect { paneRect.offsetBy(dx: frame.minX, dy: frame.minY) }

    private var bounded: NSRect?
    var touchRect: NSRect?
    var paneBounds: NSRect {
        if let bounded { return bounded }
        let now = paneFrame
        bounded = now
        return now
    }

    func sides(at point: NSPoint) -> HUDResizeSides {
        let glass = paneRect.insetBy(dx: Self.margin, dy: Self.margin)
        guard glass.insetBy(dx: -3, dy: -3).contains(point) else { return [] }
        let left = point.x - glass.minX, right = glass.maxX - point.x
        let bottom = point.y - glass.minY, top = glass.maxY - point.y
        var sides: HUDResizeSides = []
        let horizontal: HUDResizeSides = left < right ? .left : .right, vertical: HUDResizeSides = bottom < top ? .bottom : .top
        let nearX = min(left, right), nearY = min(bottom, top)
        if nearX < Self.edgeGrab { sides.insert(horizontal) }
        if nearY < Self.edgeGrab { sides.insert(vertical) }
        if nearX < Self.edgeGrab, nearY < Self.cornerGrab { sides.insert(vertical) }
        if nearY < Self.edgeGrab, nearX < Self.cornerGrab { sides.insert(horizontal) }
        if !sides.isEmpty, HUDScroller.grabbed(at: point, in: host) { return [] }
        return sides
    }

    func holdScrollers() {
        host.needsLayout = true
    }

    private var pending: NSRect?
    private var step: CADisplayLink?

    @objc private func stepResize(_ link: CADisplayLink) {
        guard let next = pending, let container = contentView as? HUDPaneContainer, container.stage != nil else {
            link.isPaused = true
            return
        }
        pending = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.stage = next
        container.layoutSubtreeIfNeeded()
        CATransaction.commit()
    }

    func stage(on visible: NSRect) {
        guard let container = contentView as? HUDPaneContainer, visible != .infinite else { return }
        let pane = frame
        let stage = visible.union(pane)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.stage = pane.offsetBy(dx: -stage.minX, dy: -stage.minY)
        setFrame(stage, display: true)
        CATransaction.commit()
    }

    func stagePane(_ pane: NSRect) {
        guard let container = contentView as? HUDPaneContainer, container.stage != nil else { return setFrame(pane, display: true) }
        container.stage = pane.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    func unstage() {
        guard let container = contentView as? HUDPaneContainer, container.stage != nil else { return }
        let pane = paneFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.stage = nil
        setFrame(pane, display: true)
        CATransaction.commit()
    }

    private static func endLiveResize(in view: NSView) {
        (view as? HUDLiveResizing)?.hudResizeEnded()
        view.subviews.forEach(endLiveResize)
    }

    func finishResize() {
        guard let done = resize else { return }
        if let next = pending, let container = contentView as? HUDPaneContainer { container.stage = next }
        pending = nil
        step?.invalidate()
        step = nil
        unstage()
        resize = nil
        handled = true
        if frame.size != done.frame.size { sized = true }
        contentView.map(Self.endLiveResize)
        let edges = HUDMotion.flushEdges(frame, in: done.visible)
        snappedEdges = edges
        HUDMotion.onSettle?(pane, frame, edges)
    }

    private static func acts(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown: true
        default: false
        }
    }

    private static func screenPoint(of event: NSEvent) -> NSPoint {
        guard let global = event.cgEvent?.location, let primary = NSScreen.screens.first else { return NSEvent.mouseLocation }
        return NSPoint(x: global.x, y: primary.frame.maxY - global.y)
    }

    override func sendEvent(_ event: NSEvent) {
        if pane == .page, Self.acts(event) { HUDController.shared.actedInPeek() }
        guard Self.resizable(pane), !HUDMotion.locked || resize != nil else { return super.sendEvent(event) }
        switch event.type {
        case .leftMouseDown:
            let sides = sides(at: event.locationInWindow)
            guard !sides.isEmpty else { return super.sendEvent(event) }
            finishResize()
            HUDMotion.stopSettling(self)
            let visible = HUDMotion.visibleFrame(at: NSEvent.mouseLocation, for: self) ?? .infinite
            resize = (sides, Self.screenPoint(of: event), frame, visible)
            sides.cursor.set()
            stage(on: visible)
        case .leftMouseDragged:
            guard let resize else { return super.sendEvent(event) }
            let point = Self.screenPoint(of: event)
            let pane = HUDMotion.resized(resize.frame, sides: resize.sides, dx: point.x - resize.point.x, dy: point.y - resize.point.y,
                                         visible: resize.visible, least: Self.minSize(self.pane))
            if let container = contentView as? HUDPaneContainer, container.stage != nil {
                pending = pane.offsetBy(dx: -frame.minX, dy: -frame.minY)
                if step == nil {
                    let link = container.displayLink(target: self, selector: #selector(stepResize(_:)))
                    link.add(to: .main, forMode: .common)
                    step = link
                }
                step?.isPaused = false
            } else {
                setFrame(pane, display: true)
            }
        case .leftMouseUp:
            guard isResizing else { return super.sendEvent(event) }
            finishResize()
        default:
            super.sendEvent(event)
        }
    }
}

private final class HUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        HUDScroller.hold(in: self)
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        HUDScroller.hold(in: subview)
    }
}

@MainActor
@Observable
final class HUDLift {
    var armed = false { didSet { if oldValue, !armed { feel.setDown() } } }
    var scale: CGFloat = 1
    private let feel: HUDGlassFeel

    init(feel: HUDGlassFeel) {
        self.feel = feel
    }
}

final class HUDPaneContainer: NSView {
    private let host: NSView

    init(host: NSView, size: NSSize) {
        self.host = host
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        autoresizesSubviews = true
        addSubview(host)
        place()
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways,
                                                               .inVisibleRect], owner: self))
    }

    var stage: NSRect? {
        didSet {
            place()
            (window as? HUDPanel)?.paneMoved()
        }
    }
    var paneRect: NSRect { stage ?? bounds }

    private func place() {
        let pane = paneRect
        if host.frame != pane { host.frame = pane }
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { place() }

    private var hovered: HUDResizeSides = []

    private func hover(_ event: NSEvent) {
        guard let panel = window as? HUDPanel, !panel.isResizing, !HUDMotion.locked else { return }
        let sides = panel.sides(at: event.locationInWindow)
        if !sides.isEmpty {
            sides.cursor.set()
        } else if !hovered.isEmpty {
            NSCursor.arrow.set()
        }
        hovered = sides
    }

    override func mouseMoved(with event: NSEvent) { hover(event); super.mouseMoved(with: event) }
    override func mouseEntered(with event: NSEvent) { hover(event) }
    override func cursorUpdate(with event: NSEvent) { hover(event) }
    override func mouseExited(with event: NSEvent) {
        if !hovered.isEmpty, (window as? HUDPanel)?.isResizing != true { NSCursor.arrow.set() }
        hovered = []
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

private struct HUDPaneRoot<Content: View>: View {
    let pane: HUDPane
    let lift: HUDLift
    let feel: HUDGlassFeel
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        sized
            .hudWords()
            .environment(\.hudFeel, feel)
            .environment(\.hudCoat, HUDGlass.Coat.of(HUDController.shared.glass))
            .environment(\.hudLifted, lift.armed)
            .scaleEffect(lift.armed && !reduceMotion ? HUDMotion.liftScale : lift.scale)
            .animation(Animation.respecting(HUDGlass.rise, reduceMotion: reduceMotion), value: lift.armed)
            .padding(HUDPanel.margin)
            .coordinateSpace(.named(HUDGlass.space))
    }

    @ViewBuilder private var sized: some View {
        if HUDPanel.resizable(pane) {
            content.frame(minWidth: HUDPanel.minSize(pane).width, maxWidth: .infinity,
                          minHeight: HUDPanel.minSize(pane).height, maxHeight: .infinity)
        } else {
            content.fixedSize()
        }
    }
}
