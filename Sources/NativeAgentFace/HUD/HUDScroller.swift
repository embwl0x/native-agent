// Blueprint: | `HUDScroller.swift` | `HUDScroller`: a scroller on the HUD's glass is a knob, never a track: no slot drawn, a slim capsule of white ink edged in black at the deepest the words' edge reaches (`GlassLook.haloMost`, so it reads at every clearness; it does not follow a pane's own look), opaque white on an opaque edge under Increase Contrast or Reduce Transparency, along the knob AppKit places, centred in a lane of its own width; the transcript's scroll view gets `HUDTranscriptScroller`, its own `TranscriptScroller` (whole-conversation place, thumb and seek, its controller carried over) drawn as the same knob; each knob is put on once, has the scroll view hide it while its content fits and, under the user's Always setting, holds the scroll view to the legacy style even where its maker asked for overlay, so the knob stays while the content overflows, its lane taken beside the content (overlay, the system's choice otherwise, shows and fades it over the content); a subtree added to the pane's hosting root is walked once as it is added (`hold(in:)`), and after that `HUDScrollerWatch` notes each scroll view still owed its knob when a view in it changes frame or scrolls, and one turn of the main queue settles just those, without forcing layout; a scroll view a descendant inserts already at its final frame keeps the system's scroller until something in it moves or scrolls; `grabbed(at:in:)` says the pointer is on a showing knob, asked of the knobs put on, never by walking the pane, so the pane's edge resize yields there |

import AppKit
import Dispatch
import NativeAgentShared

protocol HUDKnob: NSScroller {}

final class HUDScroller: NSScroller, HUDKnob {
    nonisolated static let knob: CGFloat = 6
    nonisolated static let edge: CGFloat = 1
    nonisolated static let lane: CGFloat = knob + NativeAgentSpacing.xs

    static func hold(in view: NSView) {
        if let scroll = view as? NSScrollView { hold(scroll) }
        for subview in view.subviews { hold(in: subview) }
    }

    fileprivate static func owed(_ scroll: NSScrollView) -> Bool {
        (scroll.hasVerticalScroller && scroll.verticalScroller.map { !($0 is any HUDKnob) } == true)
            || (scroll.hasHorizontalScroller && scroll.horizontalScroller.map { !($0 is any HUDKnob) } == true)
            || !scroll.autohidesScrollers
            || (NSScroller.preferredScrollerStyle == .legacy && scroll.scrollerStyle != .legacy)
    }

    static func grabbed(at point: NSPoint, in window: NSWindow) -> Bool {
        HUDScrollerWatch.shared.knobs.allObjects.contains { $0.window === window && grabs($0, at: point) }
    }

    fileprivate static func hold(_ scroll: NSScrollView) {
        guard owed(scroll) else { return }
        if NSScroller.preferredScrollerStyle == .legacy, scroll.scrollerStyle != .legacy { scroll.scrollerStyle = .legacy }
        var swapped = false
        if scroll.hasVerticalScroller, let old = scroll.verticalScroller, !(old is any HUDKnob) {
            scroll.verticalScroller = knob(replacing: old, vertical: true)
            swapped = true
        }
        if scroll.hasHorizontalScroller, let old = scroll.horizontalScroller, !(old is any HUDKnob) {
            scroll.horizontalScroller = knob(replacing: old, vertical: false)
            swapped = true
        }
        if !scroll.autohidesScrollers { scroll.autohidesScrollers = true }
        if swapped { scroll.reflectScrolledClipView(scroll.contentView) }
    }

    private static func knob(replacing old: NSScroller, vertical: Bool) -> NSScroller {
        let long = 2 * lane
        let frame = NSRect(x: 0, y: 0, width: vertical ? lane : long, height: vertical ? long : lane)
        let next: NSScroller
        if let transcript = old as? TranscriptScroller {
            let kept = HUDTranscriptScroller(frame: frame)
            kept.controller = transcript.controller
            next = kept
        } else {
            next = HUDScroller(frame: frame)
        }
        next.controlSize = old.controlSize
        HUDScrollerWatch.shared.knobs.add(next)
        return next
    }

    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        lane
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() { Self.draw(self) }

    fileprivate static func draw(_ scroller: NSScroller) {
        let along = scroller.rect(for: .knob), bounds = scroller.bounds
        guard !along.isEmpty else { return }
        let thick = knob
        let shape = bounds.height > bounds.width
            ? NSRect(x: bounds.midX - thick / 2, y: along.minY, width: thick, height: max(along.height, thick))
            : NSRect(x: along.minX, y: bounds.midY - thick / 2, width: max(along.width, thick), height: thick)
        let workspace = NSWorkspace.shared
        let strong = workspace.accessibilityDisplayShouldIncreaseContrast || workspace.accessibilityDisplayShouldReduceTransparency
        let path = NSBezierPath(roundedRect: shape.insetBy(dx: edge / 2, dy: edge / 2),
                                xRadius: (thick - edge) / 2, yRadius: (thick - edge) / 2)
        NSColor.white.withAlphaComponent(strong ? 1 : HUDGlass.rimRaised).setFill()
        path.fill()
        NSColor.black.withAlphaComponent(strong ? 1 : GlassLook.haloMost).setStroke()
        path.lineWidth = edge
        path.stroke()
    }

    private static func grabs(_ scroller: NSScroller, at point: NSPoint) -> Bool {
        guard scroller.isEnabled, !scroller.isHiddenOrHasHiddenAncestor else { return false }
        let knob = scroller.rect(for: .knob), bounds = scroller.bounds
        guard !knob.isEmpty else { return false }
        let grip = bounds.height > bounds.width
            ? NSRect(x: bounds.minX, y: knob.minY, width: bounds.width, height: knob.height)
            : NSRect(x: knob.minX, y: bounds.minY, width: knob.width, height: bounds.height)
        return scroller.convert(grip, to: nil).contains(point)
    }
}

final class HUDTranscriptScroller: TranscriptScroller, HUDKnob {
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        HUDScroller.lane
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {}

    override func drawKnob() { HUDScroller.draw(self) }
}

@MainActor
final class HUDScrollerWatch: NSObject {
    static let shared = HUDScrollerWatch()
    let knobs = NSHashTable<NSScroller>.weakObjects()
    private let owed = NSHashTable<NSScrollView>.weakObjects()
    private var pending = false

    func start() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(changed(_:)), name: NSView.frameDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(changed(_:)), name: NSView.boundsDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(inkChanged(_:)),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        owed.removeAllObjects()
    }

    private func settle() {
        pending = false
        let scrolls = owed.allObjects
        owed.removeAllObjects()
        for scroll in scrolls where scroll.window is HUDPanel { HUDScroller.hold(scroll) }
    }

    @objc private func changed(_ notification: Notification) {
        guard let view = notification.object as? NSView, view.window is HUDPanel,
              let scroll = (view as? NSScrollView) ?? view.enclosingScrollView, !owed.contains(scroll), HUDScroller.owed(scroll) else { return }
        owed.add(scroll)
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { self.settle() }
    }

    @objc private func inkChanged(_ notification: Notification) {
        knobs.allObjects.forEach { $0.needsDisplay = true }
    }
}
