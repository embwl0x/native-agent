// Blueprint: | `HUDScroller.swift` | `HUDScroller`: a scroller on the HUD's glass is a knob, never a track: no slot drawn, a slim capsule of white ink edged in black at the deepest the words' edge reaches (`GlassLook.haloMost`, so it reads at every clearness; it does not follow a pane's own look), opaque white on an opaque edge under Increase Contrast or Reduce Transparency, along the knob AppKit places, centred in a lane of its own width; `hold(in:)` puts it on every scroll view under a pane's hosting root, has the scroll view hide it while its content fits and, under the user's Always setting, holds the scroll view to the legacy style even where its maker asked for overlay, so the knob stays while the content overflows, its lane taken beside the content (overlay, the system's choice otherwise, shows and fades it over the content); the root holds when it lays out and when a subview is added to it, and `HUDScrollerWatch` asks it to lay out again whenever a view in a HUD window changes frame inside a scroll view still owed its knob (a scroll view sized in place, a document growing to overflow); a scroll view a descendant inserts already at its final frame, whose content never changes frame, keeps the system's scroller until the root next lays out; `grabbed(at:in:)` says the pointer is on a showing knob, so the pane's edge resize yields there |

import AppKit
import NativeAgentShared

final class HUDScroller: NSScroller {
    nonisolated static let knob: CGFloat = 6
    nonisolated static let edge: CGFloat = 1
    nonisolated static let lane: CGFloat = knob + NativeAgentSpacing.xs

    static func hold(in view: NSView) {
        HUDScrollerWatch.shared.start()
        walk(view)
    }

    private static func walk(_ view: NSView) {
        if let scroll = view as? NSScrollView { hold(scroll) }
        for subview in view.subviews { walk(subview) }
    }

    static func owed(_ scroll: NSScrollView) -> Bool {
        (scroll.hasVerticalScroller && scroll.verticalScroller.map { !($0 is HUDScroller) } == true)
            || (scroll.hasHorizontalScroller && scroll.horizontalScroller.map { !($0 is HUDScroller) } == true)
            || !scroll.autohidesScrollers
            || (NSScroller.preferredScrollerStyle == .legacy && scroll.scrollerStyle != .legacy)
    }

    static func grabbed(at point: NSPoint, in view: NSView) -> Bool {
        if let scroller = view as? HUDScroller, scroller.grabs(point) { return true }
        return view.subviews.contains { grabbed(at: point, in: $0) }
    }

    private static func hold(_ scroll: NSScrollView) {
        guard owed(scroll) else { return }
        if NSScroller.preferredScrollerStyle == .legacy, scroll.scrollerStyle != .legacy { scroll.scrollerStyle = .legacy }
        var swapped = false
        if scroll.hasVerticalScroller, let old = scroll.verticalScroller, !(old is HUDScroller) {
            scroll.verticalScroller = HUDScroller(replacing: old, vertical: true)
            swapped = true
        }
        if scroll.hasHorizontalScroller, let old = scroll.horizontalScroller, !(old is HUDScroller) {
            scroll.horizontalScroller = HUDScroller(replacing: old, vertical: false)
            swapped = true
        }
        if !scroll.autohidesScrollers { scroll.autohidesScrollers = true }
        if swapped { scroll.reflectScrolledClipView(scroll.contentView) }
    }

    private convenience init(replacing old: NSScroller, vertical: Bool) {
        let long = 2 * Self.lane
        self.init(frame: NSRect(x: 0, y: 0, width: vertical ? Self.lane : long, height: vertical ? long : Self.lane))
        controlSize = old.controlSize
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(inkChanged(_:)),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        lane
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() {
        let along = rect(for: .knob)
        guard !along.isEmpty else { return }
        let thick = Self.knob
        let shape = bounds.height > bounds.width
            ? NSRect(x: bounds.midX - thick / 2, y: along.minY, width: thick, height: max(along.height, thick))
            : NSRect(x: along.minX, y: bounds.midY - thick / 2, width: max(along.width, thick), height: thick)
        let workspace = NSWorkspace.shared
        let strong = workspace.accessibilityDisplayShouldIncreaseContrast || workspace.accessibilityDisplayShouldReduceTransparency
        let path = NSBezierPath(roundedRect: shape.insetBy(dx: Self.edge / 2, dy: Self.edge / 2),
                                xRadius: (thick - Self.edge) / 2, yRadius: (thick - Self.edge) / 2)
        NSColor.white.withAlphaComponent(strong ? 1 : HUDGlass.rimRaised).setFill()
        path.fill()
        NSColor.black.withAlphaComponent(strong ? 1 : GlassLook.haloMost).setStroke()
        path.lineWidth = Self.edge
        path.stroke()
    }

    private func grabs(_ point: NSPoint) -> Bool {
        guard window != nil, isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return false }
        let grip = bounds.height > bounds.width
            ? NSRect(x: bounds.minX, y: knob.minY, width: bounds.width, height: knob.height)
            : NSRect(x: knob.minX, y: bounds.minY, width: knob.width, height: bounds.height)
        return convert(grip, to: nil).contains(point)
    }

    @objc private func inkChanged(_ notification: Notification) {
        needsDisplay = true
    }
}

@MainActor
private final class HUDScrollerWatch: NSObject {
    static let shared = HUDScrollerWatch()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(self, selector: #selector(frameChanged(_:)), name: NSView.frameDidChangeNotification, object: nil)
    }

    @objc private func frameChanged(_ notification: Notification) {
        guard let view = notification.object as? NSView, let panel = view.window as? HUDPanel,
              let scroll = (view as? NSScrollView) ?? view.enclosingScrollView, HUDScroller.owed(scroll) else { return }
        panel.holdScrollers()
    }
}
