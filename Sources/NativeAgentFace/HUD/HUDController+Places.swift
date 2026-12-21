import AppKit
// Blueprint: | `HUDController+Places.swift` | The places' hold: the card, its places and their peek are one held thing, judged from live state each time something that can change it happens (a pointer move, any press or release, a panel resigning key, the app resigning active, a Space change, a popover, sheet or window closing, a field ending editing, the card or the peek moving, resizing or closing, a display change, the unfold finishing): held while the pointer is on them or on a window, popover or sheet of theirs, and judged afresh at once; otherwise one 0.3 s grace deadline is armed, which on firing closes the places unless the pointer came back, a press is in flight, a field in the peek is being edited, a popover or sheet of theirs or a destination in place on one of them is up, or the pointer is still moving on its way from one toward the other (then it is armed again); places opened with the pointer off the card (an accessibility press) are kept (`placesKept`): no judgment or grace closes them, a place chosen from them becomes the page and folds them; a press outside closes them at once, as does Escape sent to the peek or to a HUD pane with no text in focus and no sheet, never marked text; the controller keeps one stage per pane (`sheets(_:)`): while one holds a destination in place a hover cannot replace the page under it, Escape from any HUD pane but the command palette, which closes itself (never marked text), closes the most recently drawn destination before anything else, and a pane departing closes its destinations first (`departing`); they unfold out of the card and fold back into it on the glide, the peek leaving from the same frame; while Agents or Helpers glide open or shut inside them, the card's window is held at one height owned here (`holdPlaces`): never lower than the surface now plus every moving fold's remaining growth, released only when no fold is moving, so the surface grows and shrinks from the card's edge and the window settles once; inside means inside the surface as drawn (`placesGlass`: the reported frame cut to the card and the unfold), never the room a held window keeps, and any change to that surface clears the Presence pane's cached hit area (`placesReshaped`) |

extension HUDController {
    private static let escapeKey: UInt16 = 53
    @MainActor private static var stages: [HUDPane: PageSheetStage] = [:]

    func togglePlaces() {
        if placesOpen { return closePlaces() }
        placesKept = over(NSEvent.mouseLocation) == nil
        placesOpen = true
        placesShown = true
        lastInside = nil
        unfoldPlaces(to: 1)
        judgePlaces()
    }

    func closePlaces() {
        endGrace()
        placesOpen = false
        placesKept = false
        lastInside = nil
        endPeek()
        unfoldPlaces(to: 0)
    }

    private func unfoldPlaces(to target: CGFloat) {
        unfolding?.cancel()
        unfolding = nil
        guard let presence = panels[.presence], presence.isVisible, placesShown, placesUnfold != target else {
            placesUnfold = target
            placesShown = placesOpen
            return
        }
        let animator = HUDPresenceAnimator(on: presence, from: placesUnfold, to: target, apply: { HUDController.shared.placesUnfold = $0 }) {
            let hud = HUDController.shared
            hud.unfolding = nil
            hud.placesUnfold = target
            hud.placesShown = hud.placesOpen
            hud.judgePlaces()
        }
        unfolding = animator
        animator.start()
    }

    func holdPlaces(_ fold: UUID, growing grow: CGFloat) {
        placesHolds[fold] = grow
        placesHeld = max(placesHeld ?? 0, placesFrame.height + placesHolds.values.reduce(0, +))
    }

    func releasePlaces(_ fold: UUID) {
        guard placesHolds.removeValue(forKey: fold) != nil, placesHolds.isEmpty else { return }
        placesHeld = nil
    }

    func placesGlass(on panel: HUDPanel) -> NSRect? {
        guard panel.pane == .presence, placesFrame.height > 0 else { return nil }
        var drawn = placesFrame
        if placesShown, placesCard > 0, !HUDMotion.reduceMotion {
            let height = placesCard + (drawn.height - placesCard) * min(max(placesUnfold, 0), 1)
            if growsUp.contains(.presence) { drawn.origin.y = drawn.maxY - height }
            drawn.size.height = height
        }
        return NSRect(x: panel.frame.minX + drawn.minX, y: panel.frame.maxY - drawn.maxY, width: drawn.width, height: drawn.height)
    }

    func judgePlaces() {
        guard placesOpen, !placesKept else { return endGrace() }
        let point = NSEvent.mouseLocation
        if let pane = over(point) {
            lastInside = (point, pane)
            if NSEvent.pressedMouseButtons == 0 { return endGrace() }
        }
        armGrace(at: point)
    }

    func pressed(at point: NSPoint, in window: NSWindow?) {
        guard placesOpen else { return }
        guard over(point, in: window) != nil else { return closePlaces() }
        judgePlaces()
    }

    func escape(_ key: UInt16, in window: NSWindow?) -> Bool {
        guard key == Self.escapeKey, let panel = window as? HUDPanel, panel.pane != .palette, panel.attachedSheet == nil else { return false }
        let text = panel.firstResponder as? NSTextView
        if text?.hasMarkedText() == true { return false }
        if let top = Self.stages.values.compactMap({ $0.top }).max(by: { $0.order < $1.order }) {
            top.close()
            return true
        }
        guard placesOpen, (panel.pane == .page && peek != nil) || text == nil else { return false }
        closePlaces()
        return true
    }

    func sheets(_ pane: HUDPane) -> PageSheetStage {
        if let stage = Self.stages[pane] { return stage }
        let stage = PageSheetStage.hud()
        Self.stages[pane] = stage
        return stage
    }

    func staging(_ pane: HUDPane) -> Bool { Self.stages[pane]?.top != nil }

    func departing(_ pane: HUDPane) { Self.stages[pane]?.closeAll() }

    func placesReshaped() {
        if let presence = panels[.presence] { presence.touchRect = nil }
    }

    func placesMoved() {
        lastInside = nil
        judgePlaces()
    }

    var editingPage: Bool {
        guard NSApp.isActive, let panel = panels[.page], panel.isVisible, panel.isKeyWindow,
              let text = panel.firstResponder as? NSTextView else { return false }
        return text.isEditable
    }

    private var editingPeek: Bool { peek != nil && editingPage }

    func placesObservers() -> [NSObjectProtocol] {
        let judge: @Sendable (Notification) -> Void = { _ in MainActor.assumeIsolated { HUDController.shared.judgePlaces() } }
        let names: [Notification.Name] = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification,
                                          NSPopover.didCloseNotification, NSWindow.willCloseNotification,
                                          NSWindow.didEndSheetNotification, NSText.didEndEditingNotification]
        let center = NotificationCenter.default
        return names.map { center.addObserver(forName: $0, object: nil, queue: .main, using: judge) }
            + [NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                  queue: .main, using: judge)]
    }

    func endGrace() {
        grace?.timer.invalidate()
        grace = nil
    }

    private func armGrace(at point: NSPoint) {
        guard grace == nil else { return }
        let timer = Timer(timeInterval: HUDMotion.holdGrace, repeats: false) { _ in
            MainActor.assumeIsolated { HUDController.shared.graceEnded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        grace = (timer, point)
    }

    private func graceEnded() {
        let from = grace?.from
        grace = nil
        guard placesOpen else { return }
        let point = NSEvent.mouseLocation
        if let pane = over(point), NSEvent.pressedMouseButtons == 0 {
            lastInside = (point, pane)
            return
        }
        if engaged || (point != from && travelling(point)) { return armGrace(at: point) }
        closePlaces()
    }

    private var engaged: Bool {
        NSEvent.pressedMouseButtons != 0 || editingPeek || heldPanels().contains { !Self.children(of: $0).isEmpty || staging($0.pane) }
    }

    private func heldPanels() -> [HUDPanel] {
        guard let presence = panels[.presence], presence.isVisible else { return [] }
        guard (peek ?? page) != nil, let pagePanel = panels[.page], pagePanel.isVisible, !HUDMotion.leaving(pagePanel) else {
            return [presence]
        }
        return [presence, pagePanel]
    }

    private func over(_ point: NSPoint, in window: NSWindow? = nil) -> HUDPane? {
        let panes = heldPanels()
        if let panel = panes.first(where: { HUDTouch.solid($0).contains(point) }) { return panel.pane }
        for panel in panes {
            if Self.children(of: panel).contains(where: { $0.frame.contains(point) }) { return panel.pane }
            if let window, Self.descends(window, from: panel) { return panel.pane }
        }
        return nil
    }

    private static func children(of panel: NSWindow) -> [NSWindow] {
        ((panel.childWindows ?? []) + [panel.attachedSheet].compactMap { $0 }).filter { $0.isVisible }
    }

    private static func descends(_ window: NSWindow, from panel: NSWindow) -> Bool {
        var next: NSWindow? = window
        while let current = next {
            if current === panel { return true }
            next = current.parent ?? current.sheetParent
        }
        return false
    }

    private func travelling(_ point: NSPoint) -> Bool {
        guard let last = lastInside, let toward = heldPanels().first(where: { $0.pane != last.pane }) else { return false }
        return Self.heads(from: last.point, through: point, into: HUDTouch.solid(toward))
    }

    private static func heads(from start: NSPoint, through point: NSPoint, into target: NSRect) -> Bool {
        let dx = point.x - start.x, dy = point.y - start.y
        guard dx != 0 || dy != 0 else { return false }
        var near: CGFloat = 1, far = CGFloat.infinity
        for (origin, delta, low, high) in [(start.x, dx, target.minX, target.maxX), (start.y, dy, target.minY, target.maxY)] {
            if delta == 0 {
                if origin < low || origin > high { return false }
                continue
            }
            let a = (low - origin) / delta, b = (high - origin) / delta
            near = max(near, min(a, b))
            far = min(far, max(a, b))
        }
        return near <= far
    }
}
