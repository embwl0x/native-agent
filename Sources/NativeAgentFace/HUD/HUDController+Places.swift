import AppKit
import Dispatch
import NativeAgentShared
// Blueprint: | `HUDController+Places.swift` | The places' hold: the card, its places and their peek are one held thing, judged from live state each time something that can change it happens (a pointer move, any press or release, a panel resigning key, the app resigning active, a Space change, a popover, sheet or window closing, a field ending editing, the card or the peek moving, resizing or closing, a display change, the unfold finishing): held while the pointer is on them or on a window, popover or sheet of theirs, and judged afresh at once; a press, edit, popover, sheet or destination holds until release, otherwise one 0.3 s grace deadline closes the places unless held again or the pointer is still travelling between them; places opened with the pointer off the card (an accessibility press) are kept (`placesKept`): no judgment or grace closes them, a place chosen from them becomes the page and folds them; a press outside closes them at once, as does Escape in its turn (`HUDController+Folding.swift`); the controller keeps one stage per pane (`sheets(_:)`), gone with its window: while one holds a destination in place, or the page is folded, a hover cannot replace the page under it, and only a pane that closes ends them; they unfold out of the card and fold back into it on the glide, the peek leaving from the same frame; while Agents or Helpers glide open or shut inside them, or the card's own lines come and go, the card's window is held at one height owned here (`holdPlaces`): never lower than the surface now plus every moving fold's remaining growth, released only when no fold is moving, so the surface grows and shrinks from the card's edge and the window settles once; inside means inside the surface as drawn (`placesGlass`: the reported frame cut to the card and the unfold), never the room a held window keeps, and any change to that surface settles the clicks again in that frame (`placesReshaped`) |

extension HUDController {
    func togglePlaces() {
        if placesOpen { return closePlaces() }
        restChat()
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
        let animator = HUDPresenceAnimator(on: presence, moving: .fold, from: placesUnfold, to: target, apply: { HUDController.shared.placesUnfold = $0 }) {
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
        let first = placesHolds.isEmpty
        placesHolds[fold] = grow
        if first { judgeLines() }
        placesHeld = max(placesHeld ?? 0, placesFrame.height + placesHolds.values.reduce(0, +))
    }

    func releasePlaces(_ fold: UUID) {
        guard placesHolds.removeValue(forKey: fold) != nil, placesHolds.isEmpty else { return }
        placesHeld = nil
        judgeLines()
    }

    func placesGlass(on panel: HUDPanel) -> NSRect? {
        guard panel.pane == .presence, !panel.lift.away, placesFrame.height > 0 else { return nil }
        var drawn = placesFrame
        if placesShown, placesCard > 0, !HUDMotion.reduceMotion {
            let height = placesCard + (drawn.height - placesCard) * min(max(placesUnfold, 0), 1)
            if growsUp.contains(.presence) { drawn.origin.y = drawn.maxY - height }
            drawn.size.height = height
        }
        return NSRect(x: panel.frame.minX + drawn.minX, y: panel.frame.maxY - drawn.maxY, width: drawn.width, height: drawn.height)
    }

    func judgePlaces() {
        judgePointer()
        guard placesOpen, !placesKept, !paletteOpen else { return endGrace() }
        let point = NSEvent.mouseLocation
        if let pane = over(point) {
            lastInside = (point, pane)
            return endGrace()
        }
        if engaged { return endGrace() }
        armGrace(at: point)
    }

    func pressed(at point: NSPoint, in window: NSWindow?) {
        guard placesOpen, !paletteOpen else { return }
        guard over(point, in: window) != nil else { return closePlaces() }
        judgePlaces()
    }

    func sheets(_ pane: HUDPane) -> PageSheetStage {
        if let stage = stages[pane] { return stage }
        let stage = PageSheetStage.hud()
        if pane == .chat { stage.changed = {
            HUDController.shared.judgeReading()
        } }
        if pane == .page || pane == .presence { stage.changed = { HUDController.shared.judgePlaces() } }
        if case .own = pane { stage.changed = { HUDController.shared.judgeVisit() } }
        stages[pane] = stage
        return stage
    }

    func staging(_ pane: HUDPane) -> Bool { stages[pane]?.top != nil }

    func placesReshaped() {
        guard let presence = panels[.presence] else { return }
        presence.touchRect = nil
        HUDTouch.shared.sense()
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
        let judge: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                guard HUDController.shared.placesOpen else { return }
                DispatchQueue.main.async { HUDController.shared.judgePlaces() }
            }
        }
        let names: [Notification.Name] = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification,
                                          NSPopover.didCloseNotification, NSWindow.willCloseNotification,
                                          NSWindow.didEndSheetNotification, NSText.didEndEditingNotification,
                                          NSControl.textDidEndEditingNotification]
        let center = NotificationCenter.default
        return names.map { center.addObserver(forName: $0, object: nil, queue: .main, using: judge) }
            + [NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                  queue: .main, using: judge)]
    }

    func endGrace() {
        guard let timer = grace?.timer else { return }
        timer.invalidate()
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
        guard !engaged else { return }
        if point != from, travelling(point) { return armGrace(at: point) }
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

    func over(_ point: NSPoint, in window: NSWindow? = nil) -> HUDPane? {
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
