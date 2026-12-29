import AppKit
import NativeAgentShared
// Blueprint: | `HUDController+Own.swift` | The agent's pane windows (`framePane`): one closed or tossed with its place forgotten, unless it went back into its conversation; one that rests in the card given no window, only its line there (`HUDController+Watch.swift`); one already up given its new drawing where it stands, moved only by a place or size it was not given before (`asked`, which only spots a repeat; what this very call was granted is what it answers as `accepted`), through the one decision (`move`), and brought forward only by that; a new one ordered in unseen at its real width, waited for until its drawing is measured or cannot come, then placed once at its real height with one reading of the desk, which the answer reuses, and shown, yielding to a resting pointer, an ask that replaces it while it opens taking over what it asked (`HUDPanel.Opening`), one cancelled while it is measured leaving nothing behind, or for a quiet return where and how deep the user left it. Its height follows its drawing (`hug`, `hugged`) until a height the agent gives or the user's resize makes it exact: between one row and the lesser of 70% of the display and the room up to the nearest other pane in the way it grows, scrolling inside past that, a drawing's height credited only to the width it was measured at; whether the user has hold of one whose showing is leaving, asked again when they let go (`owes`); a pane's standing and depth forgotten when it is retired, its window up or not (`retired`); the room it answers with, and a kept pane's own window and glass |

extension HUDController {
    private static let hugCeiling: CGFloat = 0.7

    func framePane(_ ask: PaneRoom.Ask) async -> PaneRoom {
        let key = PageFaceKey.pane(ask.session, ask.id)
        if ask.close {
            let prefix = PageFaceKey.panes + (ask.session.isEmpty ? "" : ask.session + "/")
            let tossed = { (held: String) in ask.id.isEmpty ? held.hasPrefix(prefix) : held == key }
            for pane in Array(panels.keys) {
                if case .own(let held) = pane, tossed(held) { close(pane) }
            }
            let back = Set(ask.returned ?? [])
            forget { tossed($0) && !back.contains($0) }
            for page in watches.map(\.page) where tossed(page) { unwatch(page) }
            RendererProtection.shared.publish()
            return room()
        }
        guard isOn, !ask.id.isEmpty, let appModel else { return room() }
        let pane = HUDPane.own(key)
        if ask.host == .card {
            if !visits(pane), let panel = panels[pane], !HUDMotion.leaving(panel) { close(pane) }
            forget { $0 == key }
            watch(key)
            return room()
        }
        keepVisit(key)
        unwatch(key)
        if let ended = panels[pane], ended.isVisible, !HUDMotion.leaving(ended),
           appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self) == nil {
            close(pane)
            forget { $0 == key }
        }
        if let leaving = panels[pane], HUDMotion.leaving(leaving) { panels[pane] = nil }
        if ask.quiet == true, panels[pane]?.opening != nil { return room() }
        guard let panel = panels[pane], panel.isVisible, panel.opening == nil else { return await open(pane, ask, appModel: appModel) }
        return ask.quiet == true ? room() : await update(panel, ask)
    }

    private func update(_ panel: HUDPanel, _ ask: PaneRoom.Ask) async -> PaneRoom {
        let key = panel.pane.key
        var next = ask
        if let before = asked[key] {
            if ask.place == before.place, ask.x == before.x, ask.y == before.y { (next.place, next.x, next.y) = (nil, nil, nil) }
            if ask.width == before.width, ask.height == before.height { (next.width, next.height) = (nil, nil) }
        }
        var held: String?, granted: PaneRoom.Ask?
        if next.moves {
            let start = folded(panel) ? standing(panel.pane)?.spot.placed() ?? resting(panel) : resting(panel)
            held = move(panel, to: framed(start, next), by: .agent, sized: next.height != nil).map { Self.held(next, $0) }
            if held == nil {
                granted = next
                asked[key] = Self.merged(next, over: asked[key])
                present(panel, yielding: true)
            }
        }
        let why = await settled(panel, ask.revision)
        return answer(room(), unsettled: why, held: held, granted: granted)
    }

    private func answer(_ now: PaneRoom, unsettled: String?, held: String? = nil, granted: PaneRoom.Ask? = nil) -> PaneRoom {
        var room = now
        (room.unsettled, room.held, room.accepted) = (unsettled, held, granted)
        return room
    }

    private func open(_ pane: HUDPane, _ given: PaneRoom.Ask, appModel: AppModel) async -> PaneRoom {
        let key = pane.key, panel = panels[pane] ?? make(pane, appModel: appModel)
        let ask = Self.merged(given, over: panel.opening?.ask)
        let opening = HUDPanel.Opening(ask: ask)
        panel.opening = opening
        let saved = standings[key]
        let moves = ask.moves && (saved == nil || ask.quiet != true && !HUDMotion.locked)
        let held = ask.moves && !moves && ask.quiet != true ? Self.held(ask, Self.locked) : nil
        let start = saved?.spot.placed() ?? besidePresence(ownSize(key))
        var why: String?
        var waited = false
        if folded(panel) {
            panel.opening = nil
            if moves {
                let frame = framed(start, ask)
                let spot = HUDSpot(frame, on: Self.screen(containing: frame))
                standings[key]?.spot = spot
                standings[key]?.orb = spot.folded(from: spot.frame.size)
                if ask.height != nil { standings[key]?.sized = true }
                saveLayout()
            }
            place(panel)
        } else {
            let sized = moves && ask.height != nil || saved?.sized == true
            panel.setFrame(moves ? framed(start, ask) : start, display: false)
            if !sized {
                if !panel.isVisible { HUDMotion.wait(panel) }
                panel.settleLayout()
                why = await settled(panel, ask.revision)
                waited = true
            }
            guard panel.opening?.id == opening.id, panels[pane] === panel, isOn else {
                return answer(room(), unsettled: why ?? HUDPanel.replaced)
            }
            if waited, Task.isCancelled {
                close(pane)
                return answer(room(), unsettled: why)
            }
            panel.opening = nil
        }
        if moves || ask.quiet == true { asked[key] = Self.merged(ask, over: ask.quiet == true ? nil : asked[key]) }
        let desk = HUDDesk.read()
        if !folded(panel) {
            if moves || saved == nil {
                var real = moves ? ask : PaneRoom.Ask(session: ask.session, id: ask.id, turn: nil, close: false, place: nil, x: nil, y: nil,
                                                      width: nil, height: nil)
                if real.height == nil, saved?.sized != true { real.height = natural(panel, on: start).map(Double.init) }
                var target = framed(start, real)
                if saved == nil, ask.place == nil, ask.x == nil, ask.y == nil { target = clear(target, of: panel, desk: desk) }
                let sized = moves && ask.height != nil || saved?.sized == true
                standings[key] = HUDStanding(spot: HUDSpot(target, on: Self.screen(containing: target)), glass: saved?.glass, sized: sized ? true : nil)
                saveLayout()
            }
            panel.setFrame(drawn(panel), display: true)
            frames[pane] = panel.frame
        }
        if ask.quiet == true { seat(panel) } else { present(panel, yielding: true) }
        hug(panel)
        RendererProtection.shared.publish()
        if !waited { why = await settled(panel, ask.revision) }
        if ask.quiet != true { await HUDMotion.arrival(panel)?.park() }
        return answer(room(desk), unsettled: why, held: held, granted: moves ? ask : nil)
    }

    private func settled(_ panel: HUDPanel, _ revision: String?) async -> String? {
        guard let revision else { return nil }
        return await panel.drawn(revision) { hug(panel) }
    }

    private static func merged(_ ask: PaneRoom.Ask, over last: PaneRoom.Ask?) -> PaneRoom.Ask {
        var merged = ask
        if ask.place == nil, ask.x == nil, ask.y == nil { (merged.place, merged.x, merged.y) = (last?.place, last?.x, last?.y) }
        if ask.width == nil, ask.height == nil { (merged.width, merged.height) = (last?.width, last?.height) }
        return merged
    }

    private static func held(_ ask: PaneRoom.Ask, _ why: String) -> String {
        let places = ask.place != nil || ask.x != nil || ask.y != nil, sizes = ask.width != nil || ask.height != nil
        return (places && sizes ? "its place and size" : places ? "its place" : "its size") + ", since " + why
    }

    private func ownPanel(_ key: String, from feel: HUDGlassFeel?) -> HUDPanel? {
        panels[.own(key)].flatMap { $0.feel === feel ? $0 : nil }
    }

    func presented(_ key: String, _ version: String?, from feel: HUDGlassFeel?) {
        guard let panel = ownPanel(key, from: feel) else { return }
        panel.present(version)
        if let version { visitShows(version, in: panel) }
    }

    func hug(_ key: String, _ drawing: HUDPanel.Drawing, from feel: HUDGlassFeel?) {
        guard let panel = ownPanel(key, from: feel) else { return }
        panel.drew(drawing)
        hug(panel)
        if panel === visitPanel { judgeVisit() }
    }

    private func unhuggable(_ panel: HUDPanel) -> String? {
        if !isOn { return "the HUD is off" }
        if !panel.isVisible { return "its window is not shown" }
        if HUDMotion.leaving(panel) { return "it is leaving" }
        if folded(panel) { return "the user has folded it to an orb" }
        if panel.opening == nil, standing(panel.pane)?.sized == true {
            return "its height is fixed, given on a show or set by the user's hand, so it does not follow its drawing"
        }
        if panel.inHand { return Self.inHand }
        return nil
    }

    func hug(_ panel: HUDPanel) {
        if let why = unhuggable(panel) { return panel.drew(why: why) }
        guard let drawing = panel.drawing else { return }
        let start = resting(panel)
        let measured = abs(drawing.width - (start.width - 2 * HUDPanel.margin)) < 1
        if panel.opening != nil {
            if measured { panel.drew(drawing.revision) }
            return
        }
        guard panel.presence < 1 || HUDMotion.destination(panel) == nil || HUDMotion.gliding(panel) else { return }
        let target = drawn(panel)
        guard abs(target.height - start.height) >= 1 else {
            if measured { panel.drew(drawing.revision) }
            return
        }
        guard panel.presence < 1 else { return settle(panel) }
        HUDMotion.stopSettling(panel)
        panel.setFrame(target, display: true)
        landed(panel)
    }

    func regrow() {
        for panel in visiblePanels where panel.drawing != nil && !folded(panel) { hug(panel) }
    }

    private func natural(_ panel: HUDPanel, on start: NSRect) -> CGFloat? {
        guard let drawing = panel.drawing, let visible = Self.screen(containing: start)?.visibleFrame else { return nil }
        return max(HUDPanel.minSize(panel.pane).height, min(drawing.glass, visible.height * Self.hugCeiling))
    }

    func hugged(_ panel: HUDPanel, _ spot: HUDSpot, width: CGFloat) -> CGFloat {
        let liked = spot.placed(), margin = 2 * HUDPanel.margin
        let now = panel.isVisible && panel.opening == nil && !folded(panel) ? resting(panel) : liked
        guard let drawing = panel.drawing, abs(drawing.width - (width - margin)) < 1, let visible = spot.visible else { return now.height }
        let base = spot.placed(NSSize(width: width, height: now.height))
        let glass = base.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin)
        let others = visiblePanels.lazy.filter { $0 !== panel }.map { self.glass($0) }
            .filter { $0.minX < glass.maxX && $0.maxX > glass.minX }
        let room = spot.low
            ? (others.map(\.minY).filter { $0 >= glass.maxY }.min() ?? visible.maxY) - base.minY
            : base.maxY - (others.map(\.maxY).filter { $0 <= glass.minY }.max() ?? visible.minY)
        return max(HUDPanel.minSize(panel.pane).height + margin, min(drawing.glass + margin, visible.height * Self.hugCeiling + margin, room))
    }

    func reach(_ target: NSRect, panel: HUDPanel) -> NSRect? {
        guard let visible = Self.screen(containing: target)?.visibleFrame, let spot = standing(panel.pane)?.spot else { return nil }
        let height = max(target.height, visible.height * Self.hugCeiling + 2 * HUDPanel.margin)
        return NSRect(x: target.minX, y: spot.low ? target.minY : target.maxY - height, width: target.width, height: height).intersection(visible)
    }

    func hold(_ key: String, from feel: HUDGlassFeel?) {
        ownPanel(key, from: feel)?.handled = true
    }

    func owes(_ key: String, from feel: HUDGlassFeel?, _ leave: @escaping @MainActor () -> Void) {
        guard isOn, let panel = ownPanel(key, from: feel), !panel.handled else { return }
        panel.owed = leave
        payOwed(visiblePanels)
    }

    func payOwed(_ panels: [HUDPanel]) {
        for panel in panels {
            guard let leave = panel.owed, !panel.inHand, !panel.isKeyWindow, HUDTouch.shared.owner !== panel else { continue }
            panel.owed = nil
            if !panel.handled { leave() }
        }
    }

    func undrawn(_ key: String, _ revision: String?, why: String, from feel: HUDGlassFeel?) {
        guard let panel = ownPanel(key, from: feel) else { return }
        panel.cannotDraw(revision, why: why)
        if panel === visitPanel { judgeVisit() }
    }

    func keptGlass(_ key: String) -> GlassLook? {
        (isOn ? standings : HUDLayout.load()?.panes ?? [:])[key]?.glass
    }

    func paneEnded(_ key: String, kept: String?, glass: GlassLook?, from feel: HUDGlassFeel?) {
        defer { RendererProtection.shared.publish() }
        guard isOn, let ending = ownPanel(key, from: feel) else { return }
        let retired = appModel?.face.slot(.page(key)).value(as: PartFaceSnapshot.self) == nil
        let frame = resting(ending)
        if retired { close(ending.pane) }
        if let kept, var place = standings[key] {
            let keeper = HUDPane.own(Self.keptPrefix + kept)
            place.glass = glass
            standings[keeper.key] = place
            order.removeAll { $0 == keeper.key }
            if let index = order.firstIndex(of: key) {
                if retired { order[index] = keeper.key }
                else { order.insert(keeper.key, at: index + 1) }
            }
            if retired {
                asked[key] = nil
                standings[key] = nil
            }
            saveLayout()
            stand(keeper, at: frame)
        } else if retired { forget { $0 == key } }
    }

    func hidePane(_ key: String, from feel: HUDGlassFeel?) {
        guard let panel = ownPanel(key, from: feel), !HUDMotion.leaving(panel) else { return }
        close(panel.pane)
        RendererProtection.shared.publish()
    }

    private func forget(_ tossed: (String) -> Bool) {
        asked = asked.filter { !tossed($0.key) }
        if isOn {
            guard standings.keys.contains(where: tossed) || order.contains(where: tossed) else { return }
            standings = standings.filter { !tossed($0.key) }
            order.removeAll(where: tossed)
            return saveLayout()
        }
        guard let layout = HUDLayout.load() else { return }
        var left = layout
        left.panes = layout.panes.filter { !tossed($0.key) }
        left.order?.removeAll(where: tossed)
        if left != layout { left.save() }
    }

    func retired(_ page: String) {
        unwatch(page)
        if panels[.own(page)] == nil { forget { $0 == page } }
    }

    private func framed(_ start: NSRect, _ ask: PaneRoom.Ask) -> NSRect {
        let margin = HUDPanel.margin
        let least = HUDPanel.minSize(.own(""))
        var frame = start
        if let width = ask.width { frame.size.width = CGFloat(width) + 2 * margin }
        if let height = ask.height { frame.size.height = CGFloat(height) + 2 * margin }
        frame.size.width = max(frame.width, least.width + 2 * margin)
        frame.size.height = max(frame.height, least.height + 2 * margin)
        let resting = Self.edges(of: start)
        if resting.contains(.maxX), !resting.contains(.minX) { frame.origin.x = start.maxX - frame.width }
        frame.origin.y = resting.contains(.minY) && !resting.contains(.maxY) ? start.minY : start.maxY - frame.height
        if let place = ask.place, let visible = Self.screen(containing: start)?.visibleFrame { frame = Self.snapped(frame, to: place, in: visible) }
        if let x = ask.x { frame.origin.x = CGFloat(x) - margin }
        if let y = ask.y { frame.origin.y = Self.primaryTop - CGFloat(y) + margin - frame.height }
        guard let visible = Self.screen(containing: frame)?.visibleFrame else { return frame }
        return WindowFrame.fit(frame, in: visible)
    }

    static func snapped(_ frame: NSRect, to place: String, in visible: NSRect) -> NSRect {
        let words = Set(place.split(separator: "_").map(String.init))
        return NSRect(x: words.contains("left") ? visible.minX : words.contains("right") ? visible.maxX - frame.width : visible.midX - frame.width / 2,
                      y: words.contains("bottom") ? visible.minY : words.contains("top") ? visible.maxY - frame.height : visible.midY - frame.height / 2,
                      width: frame.width, height: frame.height)
    }

    func room(_ desk: HUDDesk? = HUDDesk.read()) -> PaneRoom {
        var hud: [PaneRoom.Spot] = [], mine: [PaneRoom.Spot] = []
        for panel in visiblePanels {
            let frame = resting(panel)
            guard case .own(let key) = panel.pane else {
                hud.append(Self.spot(panel.pane.key, frame))
                continue
            }
            let parts = PageFaceKey.paneParts(key)
            let own = parts == nil ? nil : appModel?.face.slot(.page(key)).value(as: PartFaceSnapshot.self)?.glass
            mine.append(Self.spot(parts?.id ?? String(key.dropFirst(Self.keptPrefix.count)), frame, conversation: parts?.session,
                                  look: own ?? (parts == nil ? keptGlass(key) : nil), issue: panel.issue))
        }
        return PaneRoom(surface: isOn ? "hud" : "window",
                        displays: NSScreen.screens.map { Self.spot($0.localizedName, $0.visibleFrame, glass: false) },
                        hud: hud.sorted { $0.name < $1.name }, panes: mine.sorted { ($0.name, $0.y) < ($1.name, $1.y) },
                        front: desk?.front.map { front in front.frames.map { Self.spot(front.app, $0, glass: false) } },
                        glass: glass, solid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }

    static var primaryTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private static func spot(_ name: String, _ frame: NSRect, glass: Bool = true, conversation: String? = nil,
                             look: GlassLook? = nil, issue: String? = nil) -> PaneRoom.Spot {
        let rect = glass ? frame.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin) : frame
        return PaneRoom.Spot(name: name, x: Double(rect.minX), y: Double(primaryTop - rect.maxY), width: Double(rect.width),
                             height: Double(rect.height), display: screen(containing: frame)?.localizedName ?? "", onScreen: true,
                             conversation: conversation, glass: look, issue: issue)
    }
}
