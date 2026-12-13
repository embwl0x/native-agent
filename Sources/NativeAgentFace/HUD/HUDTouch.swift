import AppKit
// Blueprint: | `HUDTouch.swift` | `HUDTouch`: wherever the pointer is, a pane is solid to clicks over its glass and passes them through over its margin; a pane the agent sets down under the resting pointer passes clicks through until the pointer leaves it; a leaving pane is no longer followed; each move reaches the places' hover region; each move and each change of a pane's geometry tells every followed pane's glass where the pointer is and whether that pane owns the click (the frontmost pane under it that is not passing clicks through), without changing which windows take clicks |

@MainActor
final class HUDTouch {
    static let shared = HUDTouch()
    private var monitors: [Any] = []
    private var yielding: Set<ObjectIdentifier> = []
    private static let reach: CGFloat = 3

    func open() {
        guard monitors.isEmpty else { return }
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .leftMouseUp, .rightMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: { _ in
            MainActor.assumeIsolated { HUDTouch.shared.follow() }
        }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { event in
            MainActor.assumeIsolated { HUDTouch.shared.follow() }
            return event
        }) { monitors.append(local) }
        follow()
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        yielding = []
    }

    func yield(_ panel: HUDPanel) {
        guard Self.solid(panel).contains(NSEvent.mouseLocation) else { return }
        yielding.insert(ObjectIdentifier(panel))
    }

    func follow() {
        guard !monitors.isEmpty else { return }
        let pressed = NSEvent.pressedMouseButtons != 0
        if !pressed { HUDDrag.buttonsUp() }
        let point = NSEvent.mouseLocation
        let panels = HUDController.shared.visiblePanels
        yielding.formIntersection(panels.map { ObjectIdentifier($0) })
        for panel in panels {
            let over = Self.solid(panel).contains(point)
            if !over { yielding.remove(ObjectIdentifier(panel)) }
            let solid = over && !yielding.contains(ObjectIdentifier(panel))
            if pressed, !solid { continue }
            guard panel.ignoresMouseEvents == solid else { continue }
            panel.ignoresMouseEvents = !solid
            if !solid, !panel.isResizing { NSCursor.arrow.set() }
        }
        sense(point, among: panels)
        if !pressed { HUDController.shared.pointerMoved(to: point) }
    }

    func sense() {
        guard !monitors.isEmpty else { return }
        sense(NSEvent.mouseLocation, among: HUDController.shared.visiblePanels)
    }

    private func sense(_ point: NSPoint, among panels: [HUDPanel]) {
        let under = panels.filter { Self.solid($0).contains(point) && !yielding.contains(ObjectIdentifier($0)) }
        let owner = under.count < 2 ? under.first : Self.frontmost(of: under)
        for panel in panels { panel.sense(point, owns: panel === owner) }
    }

    private static func frontmost(of panels: [HUDPanel]) -> HUDPanel? {
        guard let order = NSWindow.windowNumbers(options: [])?.map(\.intValue) else { return nil }
        return panels.compactMap { panel in order.firstIndex(of: panel.windowNumber).map { (panel, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    static func solid(_ panel: HUDPanel) -> NSRect {
        let inset = HUDPanel.margin - reach
        return panel.paneFrame.insetBy(dx: inset, dy: inset)
    }
}
