import AppKit
import NativeAgentShared
// Blueprint: | `HUDTouch.swift` | `HUDTouch`: wherever the pointer is, a pane is solid to clicks over its glass and passes them through over its margin (Presence over its surface as drawn, `placesGlass`, so the room its window keeps while the places or a fold in them unfold or fold passes clicks through and counts as outside the places' hold); a pane the agent sets down under the resting pointer passes clicks through until the pointer leaves it; a leaving pane is no longer followed; each move, each press or release of any button (a press with the window it landed in) and an unmodified Escape with its window reach the places' hold, and each press reaches the command palette, which a press outside its glass closes; on each move, each press and each real change of a pane's frame or stage, one pass settles which windows take clicks and which pane owns the click (`owner`: the frontmost pane under the pointer that is not passing clicks through, what a leaving pane's retirement reads), against each pane's cached hit area (`HUDPanel.touchRect`, cleared when its frame, stage or the places' surface changes) and the panes' window order cached until a pane is ordered or made key or a press lands; once per display frame, one pending update at most, it publishes the owner to each pane's glass and the latest pointer to each pane within reach of it (by `HUDPanel.paneBounds`, never a staging window) or still lit; distant panes are not touched |

@MainActor
final class HUDTouch {
    static let shared = HUDTouch()
    private var monitors: [Any] = []
    private var yielding: Set<ObjectIdentifier> = []
    private let display = DisplayFrame()
    private var lighting = false
    private var order: [Int]?
    private(set) weak var owner: HUDPanel?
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
            let window = event.window
            MainActor.assumeIsolated { HUDTouch.shared.follow(pressing: pressing, in: window) }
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
        order = nil
        owner = nil
    }

    func reordered() { order = nil }

    func yield(_ panel: HUDPanel) {
        guard hit(panel).contains(NSEvent.mouseLocation) else { return }
        yielding.insert(ObjectIdentifier(panel))
    }

    func follow(pressing: Bool = false, in window: NSWindow? = nil) {
        guard !monitors.isEmpty else { return }
        if NSEvent.pressedMouseButtons == 0 { HUDDrag.buttonsUp() }
        let point = NSEvent.mouseLocation
        settle(at: point)
        if pressing {
            order = nil
            HUDController.shared.pressedPalette(at: point)
            HUDController.shared.pressed(at: point, in: window)
        } else {
            HUDController.shared.judgePlaces()
        }
    }

    func sense() {
        guard !monitors.isEmpty else { return }
        settle(at: NSEvent.mouseLocation)
    }

    private func settle(at point: NSPoint) {
        let pressed = NSEvent.pressedMouseButtons != 0
        let panels = HUDController.shared.visiblePanels
        yielding.formIntersection(panels.map { ObjectIdentifier($0) })
        var under: [HUDPanel] = []
        for panel in panels {
            let id = ObjectIdentifier(panel)
            let over = hit(panel).contains(point)
            if !over { yielding.remove(id) }
            let solid = over && !yielding.contains(id)
            if solid { under.append(panel) }
            if pressed, !solid { continue }
            guard panel.ignoresMouseEvents == solid else { continue }
            panel.ignoresMouseEvents = !solid
            if !solid, !panel.isResizing { NSCursor.arrow.set() }
        }
        owner = under.count < 2 ? under.first : frontmost(of: under)
        lightNextFrame()
    }

    private func hit(_ panel: HUDPanel) -> NSRect {
        if let rect = panel.touchRect { return rect }
        let rect = Self.solid(panel)
        panel.touchRect = rect
        return rect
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
            await display.next()
            lighting = false
            light()
        }
    }

    private func light() {
        guard !monitors.isEmpty else { return }
        let point = NSEvent.mouseLocation
        let approach = HUDGlass.approach - HUDPanel.margin
        for panel in HUDController.shared.visiblePanels where !panel.isResizing {
            panel.feel.own(panel === owner)
            let pane = panel.paneBounds
            guard panel.feel.lit || pane.insetBy(dx: -approach, dy: -approach).contains(point) else { continue }
            panel.sense(point, pane: pane)
        }
    }

    static func solid(_ panel: HUDPanel) -> NSRect {
        if let glass = HUDController.shared.placesGlass(on: panel) { return glass.insetBy(dx: -reach, dy: -reach) }
        let inset = HUDPanel.margin - reach
        return panel.paneBounds.insetBy(dx: inset, dy: inset)
    }
}
