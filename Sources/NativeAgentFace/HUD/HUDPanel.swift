// Blueprint: | `HUDPanel.swift` | `HUDPanel`: one clear-glass panel per HUD pane, the agent's own panes each one by its key; the panes typed in (chat, page, Work, the agent's panes, the command palette) are app windows a click activates, Presence is non-activating; drawn at the presence (opacity and scale of glass and content) and on the still stage `HUDMotion` steps it through; its first look at a press: an edge resizes (`HUDPanel+Resize.swift`), the grip under it takes a drag (`HUDDrag`), and the hand's end (`endHand` keeps what it did, `cancelHand` puts it back, `dropHand` lets go as the window leaves); a press or key brings it forward in the user's order; keeps its pane's real bounds on screen (`paneBounds`, read once per real change of its frame or stage) and `HUDTouch`'s cached hit area for it (`touchRect`, cleared with them); tells its glass (`HUDGlassFeel`) whether it is shown and when it is set down; marks itself handled once the user's hand has moved or resized it or acted in its pane; it holds the drawing its pane last reported (`Drawing`: its natural glass height, the presentation revision and the width it was measured at), the revision it cannot draw and why, and whoever awaits a show's settled height (`drawn`: settled once that revision's drawing at the pane's own width has been hugged, or at once with the plain reason it cannot be: replaced by a newer show, already known undrawable, folded, its height fixed, closed or cancelled); its root draws the pane or, folded, its orb (`HUDLift`), the pane's content kept and told it is out of sight, its motion resting once the fold lands or the window is covered; keeps the field that had the keyboard and its selection while it is put aside (`keepFocus`, `returnFocus`); moves onto its still stage and off it without its pane changing size, being sized for as long as it stands there, by the user's edge or a glide (`isSizing`), and tells its views once as it steps off (`HUDSized`), however the sizing ended; and puts the knob (`HUDScroller`) on the scroll views of a subview added to it |

import AppKit
import NativeAgentShared
import Observation
import SwiftUI

enum HUDPane: Hashable, Sendable {
    case presence, chat, page, work, palette
    case own(String)

    var key: String {
        switch self {
        case .presence: "presence"
        case .chat: "chat"
        case .page: "page"
        case .work: "work"
        case .palette: "palette"
        case .own(let key): key
        }
    }
}

final class HUDPanel: NSPanel, FaceEscapeWindow {
    nonisolated static let margin: CGFloat = 16
    static let chatGlass = NSSize(width: 420, height: 620)
    static let smallest: CGFloat = 100
    static let orbGlass: CGFloat = 56
    static let orb = NSSize(width: orbGlass + 2 * margin, height: orbGlass + 2 * margin)
    static func minSize(_ pane: HUDPane) -> NSSize {
        switch pane {
        case .page, .work: NSSize(width: 280, height: 200)
        case .own: NSSize(width: PaneRoom.widths.lowerBound, height: PaneRoom.heights.lowerBound)
        default: NSSize(width: NativeAgentShellLayout.minimumChatWidth, height: HUDController.shared.chatDrawn == .full ? 360 : smallest)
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
    let grips = NSHashTable<HUDGripView>.weakObjects()
    var arrival: ScopedWaiter?
    var handled = false
    var opening: Opening?
    var owed: (@MainActor () -> Void)?
    private weak var focus: NSResponder?
    private var selection: [NSValue] = []
    private(set) var heldKeys = false
    var given: HUDSpot?
    var drawing: Drawing?
    private(set) var undrawable: (revision: String?, why: String)?
    var issue: String? { undrawable?.why }
    private var waits: [Wait] = [] {
        didSet { feel.measuring = !waits.isEmpty }
    }
    private var presented: String?
    private var displaced: Set<String> = []
    private(set) var presence: CGFloat = 1
    private var landing: NSRect?

    func setPresence(_ amount: CGFloat, scale: CGFloat) {
        if presence == 0, amount > 0 { feel.setDown() }
        presence = amount
        alphaValue = amount
        if lift.scale != scale { lift.scale = scale }
    }

    struct Opening {
        let id = UUID()
        let ask: PaneRoom.Ask
    }

    struct Drawing: Equatable {
        let glass: CGFloat
        let head: CGFloat
        var watch: HUDWatched?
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
        if let undrawable, undrawable.revision == revision { return Self.cannot(undrawable.why) }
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

    func drew(_ now: Drawing) {
        drawing = now
        undrawable = nil
    }

    func cannotDraw(_ revision: String?, why: String) {
        undrawable = (revision, why)
        drew(revision, why: Self.cannot(why))
    }

    private static func cannot(_ why: String) -> String { "it cannot draw: " + why }

    private func end(_ which: (Wait) -> Bool, why: String?) {
        let ended = waits.filter(which)
        waits.removeAll(where: which)
        ended.forEach { $0.done.resume(returning: why) }
    }

    func keepFocus() {
        let now = firstResponder === self ? nil : firstResponder, editor = now as? NSTextView
        focus = editor?.isFieldEditor == true ? editor?.delegate as? NSResponder : now
        selection = editor?.selectedRanges ?? []
        heldKeys = isKeyWindow
        makeFirstResponder(nil)
    }

    @discardableResult func returnFocus(typing: Bool = false) -> Bool {
        defer { (focus, selection, heldKeys) = (nil, [], false) }
        guard let focus, (focus as? NSView)?.window === self,
              !typing || focus is NSTextField || (focus as? NSTextView)?.isEditable == true, makeFirstResponder(focus) else { return false }
        if let editor = firstResponder as? NSTextView, !selection.isEmpty,
           selection.allSatisfy({ NSMaxRange($0.rangeValue) <= (editor.string as NSString).length }) {
            editor.selectedRanges = selection
        }
        return true
    }

    func paneMoved() {
        guard !staging else { return }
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
        HUDController.shared.judgeCovered()
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        paneMoved()
    }

    func showGlass() {
        lift.show(isVisible && occlusionState.contains(.visible) && !HUDController.shared.asleep)
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        showGlass()
        HUDTouch.shared.reordered()
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        lift.show(false)
        HUDTouch.shared.reordered()
    }

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        showGlass()
        HUDTouch.shared.reordered()
    }

    override func becomeKey() {
        super.becomeKey()
        HUDController.shared.keyed.removeAll { $0 === self }
        HUDController.shared.keyed.append(self)
        HUDController.shared.raised(pane)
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
    override var canBecomeKey: Bool { Self.typed(pane) && !lift.away || arranging != nil }
    override func accessibilityTitle() -> String? { HUDController.shared.title(of: pane) }
    override func cancelOperation(_ sender: Any?) { _ = HUDController.shared.escapes(self) }

    func settleLayout() { host.layoutSubtreeIfNeeded() }

    private var resigning = false
    override func resignKey() {
        resigning = Self.typed(pane)
        defer { resigning = false }
        super.resignKey()
        endArranging(keeping: true)
        HUDTouch.shared.sense()
    }
    override func endEditing(for object: Any?) {
        if resigning { return }
        super.endEditing(for: object)
    }

    var resize: Resize?
    var arranging: NSRect?
    private var drag: HUDDrag?
    var isResizing: Bool { resize != nil }
    var isSizing: Bool { (contentView as? HUDPaneContainer)?.stage != nil }
    var inHand: Bool { isResizing || lift.armed }

    func dropHand() {
        drag?.cancel()
        drag = nil
        if arranging != nil { lift.armed = false }
        arranging = nil
        dropResize()
    }

    func endHand() {
        if lift.armed, let drag { _ = drag.release() }
        drag = nil
        endArranging(keeping: true)
        finishResize()
    }

    func cancelHand() -> Bool {
        if arranging != nil { return endArranging(keeping: false) }
        if cancelResize() { return true }
        guard lift.armed, let drag else { return false }
        drag.cancel(returning: true)
        return true
    }

    var paneRect: NSRect { (contentView as? HUDPaneContainer)?.paneRect ?? NSRect(origin: .zero, size: frame.size) }

    var whole: NSSize {
        lift.held.map { NSSize(width: $0.width + 2 * Self.margin, height: $0.height + 2 * Self.margin) }
            ?? (Self.resizable(pane) ? HUDController.shared.resting(self).size : frame.size)
    }

    var paneFrame: NSRect { paneRect.offsetBy(dx: frame.minX, dy: frame.minY) }

    private var staging = false
    private var bounded: NSRect?
    var touchRect: NSRect?
    var paneBounds: NSRect {
        if let bounded { return bounded }
        let now = paneFrame
        bounded = now
        return now
    }

    func stage(on visible: NSRect) {
        guard let container = contentView as? HUDPaneContainer, visible != .infinite else { return }
        let pane = frame
        let stage = visible.union(pane)
        restage {
            container.stage = pane.offsetBy(dx: -stage.minX, dy: -stage.minY)
            setFrame(stage, display: true)
        }
    }

    private func restage(_ change: () -> Void) {
        staging = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
        staging = false
        paneMoved()
    }

    func stagePane(_ pane: NSRect) {
        guard let container = contentView as? HUDPaneContainer, container.stage != nil else { return setFrame(pane, display: true) }
        container.stage = pane.offsetBy(dx: -frame.minX, dy: -frame.minY)
    }

    func unstage() {
        guard let container = contentView as? HUDPaneContainer, container.stage != nil else { return }
        let pane = paneFrame
        restage {
            setFrame(pane, display: false)
            container.stage = nil
            displayIfNeeded()
        }
        Self.tellSized(container)
    }

    private static func tellSized(_ view: NSView) {
        (view as? HUDSized)?.hudSized()
        view.subviews.forEach(tellSized)
    }

    private static func acts(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown: true
        default: false
        }
    }

    static func screenPoint(of event: NSEvent) -> NSPoint {
        guard let global = event.cgEvent?.location, let primary = NSScreen.screens.first else { return NSEvent.mouseLocation }
        return NSPoint(x: global.x, y: primary.frame.maxY - global.y)
    }

    private static func away(_ event: NSEvent) -> NSEvent {
        NSEvent.mouseEvent(with: event.type, location: NSPoint(x: -100_000, y: -100_000), modifierFlags: event.modifierFlags,
                           timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                           clickCount: event.clickCount, pressure: event.type == .leftMouseUp ? 0 : event.pressure) ?? event
    }

    override func sendEvent(_ event: NSEvent) {
        if pane == .page, Self.acts(event) { HUDController.shared.actedInPeek() }
        if event.type == .leftMouseDown, event.clickCount == 2, HUDController.shared.enlarges(at: event.locationInWindow, in: self) {
            return HUDController.shared.setChat(.full)
        }
        switch event.type {
        case .leftMouseDown:
            HUDController.shared.raised(pane)
            endHand()
            guard !HUDMotion.locked else { break }
            let sides = sides(at: event.locationInWindow)
            if !sides.isEmpty { return beginResize(sides, at: Self.screenPoint(of: event)) }
            if grips.allObjects.contains(where: { $0.holds(event.locationInWindow, in: self) }) {
                drag = HUDDrag(panel: self, at: Self.screenPoint(of: event))
            }
        case .leftMouseDragged:
            if isResizing { return resized(to: Self.screenPoint(of: event)) }
            guard let drag else { break }
            switch drag.moved(to: Self.screenPoint(of: event)) {
            case .pending: break
            case .cancelled: self.drag = nil
            case .moving: return super.sendEvent(Self.away(event))
            }
        case .leftMouseUp:
            if isResizing { return finishResize() }
            guard let drag else { break }
            self.drag = nil
            if drag.release(at: Self.screenPoint(of: event)) { return super.sendEvent(Self.away(event)) }
        case .keyDown:
            if arrange(event) || lift.away { return }
        default: break
        }
        super.sendEvent(event)
    }
}

private final class HUDHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
    var anchor: UnitPoint?
    var fold: CGFloat = 0
    var away = false
    let pane = FaceStage(shown: false)
    let orb = FaceStage(shown: false)
    var folded = false { didSet { show(orb.shown) } }

    func show(_ shown: Bool) {
        if orb.shown != shown { orb.shown = shown }
        if pane.shown != (shown && !folded) { pane.shown = shown && !folded }
    }

    var held: CGSize?
    private(set) var corner = UnitPoint.topLeading
    private var shift = CGSize.zero
    var orbOffset: CGSize { folded ? .zero : shift }

    func aim(at orb: NSRect, in whole: NSRect) {
        corner = UnitPoint(x: orb.midX < whole.midX ? 0 : 1, y: orb.midY < whole.midY ? 1 : 0)
        let at = WindowFrame.fit(orb, in: whole)
        shift = CGSize(width: corner.x == 0 ? at.minX - whole.minX : at.maxX - whole.maxX,
                       height: corner.y == 0 ? whole.maxY - at.maxY : whole.minY - at.minY)
    }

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
            guard stage != oldValue else { return }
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
        guard let panel = window as? HUDPanel, !panel.inHand, !HUDMotion.locked else { return }
        let sides = panel.sides(at: event.locationInWindow)
        guard sides != hovered || event.type == .cursorUpdate else { return }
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
        let grown = 1 - lift.fold
        let least = reduceMotion ? 1 : NativeAgentMotion.hudCardScale
        ZStack(alignment: Alignment(horizontal: lift.corner.x == 0 ? .leading : .trailing, vertical: lift.corner.y == 0 ? .top : .bottom)) {
            sized
                .environment(\.faceDrawing, lift.pane)
                .environment(\.layoutDirection, TranscriptDirection.layout)
                .frame(width: lift.held?.width, height: lift.held?.height)
                .scaleEffect(least + (1 - least) * grown, anchor: lift.corner)
                .opacity(Double(min(max(grown, 0), 1)))
                .allowsHitTesting(!lift.away)
                .accessibilityHidden(lift.away)
                .faceStage(\.facePageStage, shown: !lift.away, folded: lift.away)
            if lift.fold > 0 {
                HUDOrb(pane: pane)
                    .environment(\.faceDrawing, lift.orb)
                    .environment(\.layoutDirection, TranscriptDirection.layout)
                    .frame(width: HUDPanel.orbGlass, height: HUDPanel.orbGlass)
                    .scaleEffect(least + (1 - least) * min(lift.fold, 1))
                    .opacity(Double(min(lift.fold, 1)))
                    .offset(lift.orbOffset)
                    .allowsHitTesting(lift.away)
                    .accessibilityHidden(!lift.away)
            }
        }
        .frame(width: lift.folded ? HUDPanel.orbGlass : nil, height: lift.folded ? HUDPanel.orbGlass : nil,
               alignment: Alignment(horizontal: lift.corner.x == 0 ? .leading : .trailing, vertical: lift.corner.y == 0 ? .top : .bottom))
        .hudWords()
        .environment(\.hudPane, pane)
        .environment(\.hudFeel, feel)
        .environment(\.hudCoat, HUDGlass.Coat.of(HUDController.shared.glass))
        .environment(\.hudLifted, lift.armed)
        .scaleEffect(lift.armed && !reduceMotion ? NativeAgentMotion.hudLiftScale : lift.scale, anchor: lift.armed ? .center : lift.anchor ?? .center)
        .animation(Animation.respecting(NativeAgentMotion.popCurve, reduceMotion: reduceMotion), value: lift.armed)
        .padding(HUDPanel.margin)
        .coordinateSpace(.named(HUDGlass.space))
    }

    @ViewBuilder private var sized: some View {
        if HUDPanel.resizable(pane) {
            content.frame(minWidth: HUDPanel.minSize(pane).width, maxWidth: .infinity,
                          minHeight: pane == .chat ? HUDPanel.smallest : HUDPanel.minSize(pane).height, maxHeight: .infinity)
        } else {
            content.fixedSize()
        }
    }
}
