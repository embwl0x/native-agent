import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `HUDTouch.swift` | `HUDTouch`: what is drawn takes the click and nothing else does: a pane takes clicks as it stands, so one that lands before the pointer's move is heard is the pane's and never the app's behind it, and passes them while the pointer is over its margin (Presence over its surface as drawn, `placesGlass`; an orb over its circle as drawn this frame; the 3-point reach past the glass is only a pane's that has edges to resize); settled in the frame an edge moves, under a still pointer too: a pane moving, growing, folding or changing depth, the places unfolding or folding away, a Space or a display change, and held off only while a drag has the pointer; a pane the agent sets down under the resting pointer, and one that grows or glides under where the pointer already was with no button down (never the card unfolding the places the user opened), passes clicks until the pointer leaves it; one pass settles which windows take clicks and which pane owns the click (`owner`: the frontmost pane under the pointer that is not passing clicks), against each pane's cached hit area (`HUDPanel.touchRect`) and the panes' window order cached until it changes, and a pane that owes its leaving is asked again after each; each move, each press or release of any button (a press with the window it landed in) and an unmodified Escape with its window reach the places' hold, a view or a row being carried follows each of them first (`ViewCarry`, `RowCarry`), a drag whose button is found up ends (`HUDDrag.buttonsUp`), the pane the left button went down in is kept as where a drag of what is in it began (`pressed`), and each press reaches the command palette, which a press outside its glass closes; ownership and yielding reach the glass with the hit, only nearby moving light asks for a display frame |

@MainActor
final class HUDTouch {
    static let shared = HUDTouch()
    private var monitors: [Any] = []
    private var yielding: Set<ObjectIdentifier> = []
    private var clear: Set<ObjectIdentifier> = []
    private var last = NSPoint.zero
    private var lighting = false
    private var order: [Int]?
    private(set) weak var owner: HUDPanel?
    private(set) weak var pressed: HUDPanel?
    private static let reach: CGFloat = 3

    func open() {
        guard monitors.isEmpty else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                            .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { event in
            let pressing = event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown
            MainActor.assumeIsolated { HUDTouch.shared.follow(pressing: pressing) }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { event in
            let pressing = event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown
            let releasing = event.type == .leftMouseUp, began = event.type == .leftMouseDown
            let window = event.window
            MainActor.assumeIsolated {
                if began { HUDTouch.shared.pressed = (window?.sheetParent ?? window) as? HUDPanel }
                HUDTouch.shared.follow(pressing: pressing, releasing: releasing, in: window)
            }
            return event
        }) { monitors.append(local) }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return event }
            let key = event.keyCode
            let window = event.window
            let consumed = MainActor.assumeIsolated { HUDController.shared.escape(key, in: window) }
            return consumed ? nil : event
        }) { monitors.append(keys) }
        follow()
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        yielding = []
        clear = []
        order = nil
        owner?.feel.own(false)
        owner = nil
        pressed = nil
    }

    func reordered() {
        order = nil
        sense()
        HUDController.shared.judgeCovered()
    }

    func yield(_ panel: HUDPanel) {
        guard Self.takes(panel, NSEvent.mouseLocation) else { return }
        yielding.insert(ObjectIdentifier(panel))
    }

    func follow(pressing: Bool = false, releasing: Bool = false, in window: NSWindow? = nil) {
        guard !monitors.isEmpty else { return }
        ViewCarry.follow()
        RowCarry.follow()
        if NSEvent.pressedMouseButtons == 0, !releasing { HUDDrag.buttonsUp() }
        guard !HUDDrag.moving else { return }
        let point = NSEvent.mouseLocation
        settle(at: point)
        if pressing {
            order = nil
            HUDController.shared.pressedPalette(at: point)
            HUDController.shared.pressed(at: point, in: window)
        } else {
            HUDController.shared.judgePlaces()
            if HUDController.shared.chatOwesWay { HUDController.shared.smallMakesWay() }
        }
    }

    func sense() {
        guard !monitors.isEmpty, !HUDDrag.moving else { return }
        settle(at: NSEvent.mouseLocation)
    }

    private func settle(at point: NSPoint) {
        let pressed = NSEvent.pressedMouseButtons != 0
        let panels = HUDController.shared.visiblePanels
        if !yielding.isEmpty { yielding.formIntersection(panels.lazy.map { ObjectIdentifier($0) }) }
        var under: [HUDPanel] = [], off: Set<ObjectIdentifier> = []
        var lights = false
        for panel in panels {
            let id = ObjectIdentifier(panel)
            let over = Self.takes(panel, point)
            if !over {
                yielding.remove(id)
                if !pressed { off.insert(id) }
            } else if !pressed, clear.contains(id), Self.takes(panel, last), panel.pane != .presence || !HUDController.shared.placesOpen {
                yielding.insert(id)
            }
            let yields = yielding.contains(id)
            if panel.feel.yielding != yields {
                panel.feel.yielding = yields
                panel.feel.follow(point, in: panel.paneBounds)
            }
            if !lighting, !panel.isResizing, panel.feel.needsLight(at: point, in: panel.paneBounds) {
                if HUDMotion.reduceMotion {
                    if !yields { panel.feel.follow(point, in: panel.paneBounds) }
                } else if !yields, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                    panel.feel.follow(point, in: panel.paneBounds)
                } else {
                    lights = true
                }
            }
            let solid = over && !yields
            if solid { under.append(panel) }
            let passes = !solid && panel.frame.contains(point)
            if pressed, passes { continue }
            guard panel.ignoresMouseEvents != passes else { continue }
            panel.ignoresMouseEvents = passes
            if passes, !panel.isResizing { NSCursor.arrow.set() }
        }
        clear = off
        last = point
        let next = under.count < 2 ? under.first : frontmost(of: under)
        if next !== owner {
            owner?.feel.own(false)
            owner = next
            next?.feel.own(true)
        }
        HUDController.shared.payOwed(panels)
        if lights { lightNextFrame() }
    }

    static func takes(_ panel: HUDPanel, _ point: NSPoint) -> Bool {
        let rect = panel.touchRect ?? solid(panel)
        if panel.touchRect == nil { panel.touchRect = rect }
        guard rect.contains(point) else { return false }
        return !panel.lift.away || hypot(point.x - rect.midX, point.y - rect.midY) <= rect.width / 2
    }

    private func frontmost(of panels: [HUDPanel]) -> HUDPanel? {
        if order == nil { order = NSWindow.windowNumbers(options: [])?.map(\.intValue) }
        guard let order else { return nil }
        return panels.compactMap { panel in order.firstIndex(of: panel.windowNumber).map { (panel, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    private func lightNextFrame() {
        guard !lighting else { return }
        lighting = true
        Task {
            await FaceSession.displayFrame.next()
            lighting = false
            guard !monitors.isEmpty else { return }
            let point = NSEvent.mouseLocation
            for panel in HUDController.shared.visiblePanels where !panel.isResizing {
                let feel = panel.feel, pane = panel.paneBounds
                if feel.needsLight(at: point, in: pane), !feel.yielding || !HUDMotion.reduceMotion {
                    feel.follow(point, in: pane)
                }
            }
        }
    }

    static func solid(_ panel: HUDPanel) -> NSRect {
        if let glass = HUDController.shared.placesGlass(on: panel) { return glass }
        let glass = panel.paneBounds.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin)
        guard panel.lift.away else { return HUDPanel.resizable(panel.pane) ? glass.insetBy(dx: -reach, dy: -reach) : glass }
        let side = HUDPanel.orbGlass, offset = panel.lift.orbOffset
        return NSRect(x: panel.lift.corner.x == 0 ? glass.minX : glass.maxX - side, y: panel.lift.corner.y == 0 ? glass.maxY - side : glass.minY,
                      width: side, height: side).offsetBy(dx: offset.width, dy: -offset.height)
    }
}
