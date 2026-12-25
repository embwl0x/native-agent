import AppKit
import NativeAgentShared
// Blueprint: | `KGMapSurface+Pointer.swift` | The user's hands on the knowledge map: the ground dragged moves it, a thing dragged moves with its near ones after it, pinch and scroll zoom where the pointer is, a click opens, a double click centers, the arrows walk from thing to thing with Return to open, and each thing is an accessible button in its place |

extension KGMapSurface {
    private func spot(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func under(_ point: CGPoint) -> Int? {
        guard let map else { return nil }
        var best: (at: Int, away: CGFloat)?
        for at in map.things.indices where shown[at] {
            let middle = seen(at), away = hypot(middle.x - point.x, middle.y - point.y)
            if away <= max(map.things[at].radius * camera.zoom + 3, 11), best.map({ away < $0.away }) ?? true { best = (at, away) }
        }
        return best?.at
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { point(at: under(spot(event))) }
    override func mouseExited(with event: NSEvent) { point(at: nil) }

    private func point(at next: Int?) {
        (next == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
        guard next != hovered else { return }
        hovered = next
        keyed = nil
        stand()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = spot(event)
        glide = nil
        let thing = event.clickCount < 2 ? under(point) : pressed
        pressed = thing
        guard event.clickCount < 2 else {
            drag = nil
            return travel(to: KGMapCamera(middle: thing.map { spots[$0] } ?? ground(point), zoom: thing == nil ? camera.zoom : max(camera.zoom, 1.2)))
        }
        drag = thing.map { .thing($0, from: point, moved: false) } ?? .ground(last: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = spot(event)
        switch drag {
        case .ground(let last):
            NSCursor.closedHand.set()
            look(KGMapCamera(middle: CGPoint(x: camera.middle.x - (point.x - last.x) / camera.zoom,
                                             y: camera.middle.y - (point.y - last.y) / camera.zoom), zoom: camera.zoom))
            drag = .ground(last: point)
        case .thing(let at, let from, let moved):
            guard let map, moved || hypot(point.x - from.x, point.y - from.y) > 3 else { return }
            if !moved {
                settleDrag()
                held = at
                follow = KGMapFollow(at, in: map, spots: spots, shown: shown, still: calm)
                drag = .thing(at, from: from, moved: true)
                stand()
            }
            let spot = ground(point)
            atOnce { move(at, to: spot) }
            follow?.lead(to: spot)
            run()
        case nil: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil }
        switch drag {
        case .ground: keepCamera()
        case .thing(let at, _, let moved):
            guard moved else { return open(at) }
            held = nil
            if follow?.rests == true { settleDrag() }
            stand()
        case nil: break
        }
        point(at: under(spot(event)))
    }

    private func open(_ at: Int) {
        guard let map, map.things.indices.contains(at) else { return }
        choose(map.things[at].id)
    }

    override func scrollWheel(with event: NSEvent) {
        let step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.006 : 0.08)
        if step != 0 { zoom(by: exp(step), at: spot(event)) }
        if event.phase.isEmpty && event.momentumPhase.isEmpty || event.phase == .ended || event.momentumPhase == .ended { keepCamera() }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: max(0.2, 1 + event.magnification), at: spot(event))
        if event.phase == .ended { keepCamera() }
    }

    private func zoom(by part: CGFloat, at point: CGPoint) {
        glide = nil
        let under = ground(point), zoom = min(max(camera.zoom * part, KGMapCamera.least), KGMapCamera.most)
        look(KGMapCamera(middle: CGPoint(x: under.x - (point.x - bounds.midX) / zoom, y: under.y - (point.y - bounds.midY) / zoom), zoom: zoom))
    }

    override func becomeFirstResponder() -> Bool {
        if NSApp.currentEvent?.type == .keyDown { walk(to: selected ?? nearest(to: camera.middle) { _ in true }) }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        if keyed != nil { keyed = nil; stand() }
        return super.resignFirstResponder()
    }

    private func nearest(to spot: CGPoint, where fits: (CGPoint) -> Bool) -> Int? {
        var best: Int?, distance = CGFloat.infinity
        for at in spots.indices where shown[at] {
            let delta = CGPoint(x: spots[at].x - spot.x, y: spots[at].y - spot.y)
            guard fits(delta) else { continue }
            let away = hypot(delta.x, delta.y)
            if away < distance { best = at; distance = away }
        }
        return best
    }

    private func walk(to next: Int?) {
        guard let next, let map else { return }
        keyed = next
        stand()
        if !bounds.insetBy(dx: 32, dy: 32).contains(seen(next)) { travel(to: KGMapCamera(middle: spots[next], zoom: camera.zoom)) }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: map.things[next].name])
    }

    override func keyDown(with event: NSEvent) {
        let from = (keyed ?? selected).map { spots[$0] } ?? camera.middle
        let heading: CGPoint? = switch event.specialKey {
        case .leftArrow?: CGPoint(x: -1, y: 0)
        case .rightArrow?: CGPoint(x: 1, y: 0)
        case .upArrow?: CGPoint(x: 0, y: 1)
        case .downArrow?: CGPoint(x: 0, y: -1)
        default: nil
        }
        if let heading {
            return walk(to: nearest(to: from) { way in
                let ahead = way.x * heading.x + way.y * heading.y
                return ahead > 1 && abs(way.x * heading.y - way.y * heading.x) <= ahead
            })
        }
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        switch event.charactersIgnoringModifiers {
        case "\r", " ": if let keyed { open(keyed) } else { super.keyDown(with: event) }
        case "+", "=": zoom(by: 1.25, at: middle)
        case "-": zoom(by: 0.8, at: middle)
        case "0": showAll()
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityChildren() -> [Any]? {
        guard let map else { return [] }
        if marks.count != map.things.count {
            marks = map.things.map { thing in
                let mark = KGMapMark { [weak self, id = thing.id] in self?.choose(id) }
                mark.setAccessibilityRole(.button)
                mark.setAccessibilityLabel(thing.name)
                mark.setAccessibilityParent(self)
                return mark
            }
        }
        return map.things.indices.compactMap { at -> KGMapMark? in
            guard shown[at] else { return nil }
            let mark = marks[at], middle = seen(at), size = max(map.things[at].radius * camera.zoom, 8), kind = map.things[at].kind.capitalized
            mark.setAccessibilityValue(at == selected ? kind + ", selected" : kind)
            let frame = convert(CGRect(x: middle.x - size, y: middle.y - size, width: size * 2, height: size * 2), to: nil)
            mark.setAccessibilityFrame(window?.convertToScreen(frame) ?? frame)
            return mark
        }
    }
}

final class KGMapMark: NSAccessibilityElement {
    private let press: @MainActor @Sendable () -> Void

    init(press: @escaping @MainActor @Sendable () -> Void) {
        self.press = press
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated { press() }
        return true
    }
}
