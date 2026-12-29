// Blueprint: | `HUDController+Moving.swift` | The one place that decides where a pane goes: a hand's drop or resize, a key or menu, and the agent all come through `move`, which asks once whether the pane is held (a locked layout holds it against everyone, the user's hand against the agent) and says why, fits size and origin to the display it lands on, writes the pane's standing and saves it once; what the drawing's height, a display that went or a smaller room makes of it is worked out from that standing (`drawn`, folded panes together in `settleOrbs`) and never written back, so a display that returns brings its panes home; a small chat let go beside its card is the card's again, one sized where it is bound to the card or an orb takes the size there at once; a view out of the card is drawn beside it until the user's hand moves or sizes it, which takes it out for good; and the panes' depth, the user's: raised by a press, a first showing or a new place, kept in the layout and put back in that order (`seat`) |

import AppKit
import NativeAgentShared

extension HUDController {
    enum Mover { case user, agent }

    static let smallChat = "chat.small"
    static let locked = "the user has locked the layout"
    static let inHand = "the user's hand has it"

    func key(_ pane: HUDPane) -> String {
        guard pane == .chat else { return pane.key }
        return (chat == .away ? chatRest ?? chatDrawn : chat) == .small ? Self.smallChat : pane.key
    }

    func standing(_ pane: HUDPane) -> HUDStanding? { standings[key(pane)] }

    func resting(_ panel: HUDPanel) -> NSRect { HUDMotion.destination(panel) ?? panel.paneFrame }

    func glass(_ panel: HUDPanel) -> NSRect { resting(panel).insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin) }

    func held(_ panel: HUDPanel, from mover: Mover) -> String? {
        if mover == .agent, panel.inHand { return Self.inHand }
        return HUDMotion.locked ? Self.locked : nil
    }

    @discardableResult
    func move(_ panel: HUDPanel, to frame: NSRect, by mover: Mover, edges: Set<NSRectEdge>? = nil, sized: Bool = false,
              curve: HUDFrameAnimator.Curve = .glide) -> String? {
        if let why = held(panel, from: mover) {
            if mover == .user { settle(panel) }
            return why
        }
        if panel.pane == .chat || panel.pane == .presence { smallPath = nil }
        if mover == .user { takesVisit(panel) }
        let screen = Self.screen(containing: frame), visible = screen?.visibleFrame ?? frame
        var spot = HUDSpot(WindowFrame.fit(frame, in: visible), edges: edges, on: screen)
        if panel.pane == .chat, chat == .small, sized {
            chatResized(to: spot.frame)
            if smallVisits {
                settle(panel, curve: curve)
                return nil
            }
        }
        if panel.pane == .chat, chat == .small { standings[HUDPane.chat.key]?.folded = nil }
        if mover == .user, !sized, !folded(panel), let liked = liked(panel), liked != spot.frame.size {
            spot.frame = NSRect(x: spot.edgeSet.contains(.maxX) ? spot.frame.maxX - liked.width : spot.frame.minX,
                                y: spot.low ? spot.frame.minY : spot.frame.maxY - liked.height, width: liked.width, height: liked.height)
        }
        var kept = standing(panel.pane) ?? HUDStanding(spot: spot)
        if folded(panel) {
            kept.orb = mover == .user ? spot : spot.folded(from: spot.frame.size)
            kept.spot = mover == .user ? kept.spot.following(spot) : spot
        } else {
            kept.spot = spot
            kept.orb = nil
        }
        if sized { kept.sized = true }
        standings[key(panel.pane)] = kept
        saveLayout()
        settle(panel, curve: curve)
        return nil
    }

    private func liked(_ panel: HUDPanel) -> NSSize? {
        guard HUDPanel.resizable(panel.pane), let standing = standing(panel.pane) else { return nil }
        if panel.pane == .chat, chat == .small, standing.sized != true { return nil }
        if case .own = panel.pane, standing.sized != true { return nil }
        return standing.spot.frame.size
    }

    func drop(_ panel: HUDPanel, at frame: NSRect, edges: Set<NSRectEdge>) {
        if panel.pane == .chat, chat == .small, chatRest == nil, held(panel, from: .user) == nil,
           let beside = besideCard(frame.size),
           hypot(beside.minX - frame.minX, beside.minY - frame.minY) < HUDMotion.snapZone {
            smallPath = nil
            standings[Self.smallChat] = nil
            saveLayout()
            return settle(panel, curve: .spring)
        }
        move(panel, to: frame, by: .user, edges: edges.isEmpty ? nil : edges,
             curve: edges.isEmpty ? .easeOut(NativeAgentMotion.settleDuration) : .spring)
    }

    func settle(_ panel: HUDPanel, curve: HUDFrameAnimator.Curve = .glide) {
        if folded(panel) { return settleOrbs(moving: panel, curve: curve) }
        let target = drawn(panel)
        var stage: NSRect?
        if case .own = panel.pane { stage = reach(target, panel: panel) }
        if panel.pane == .chat, chat == .small { stage = smallReach(target) }
        HUDMotion.settle(panel, to: target, curve: curve, stage: stage)
    }

    func drawn(_ panel: HUDPanel) -> NSRect {
        let pane = panel.pane
        if pane == .chat { return key(.chat) == Self.smallChat ? smallFrame() : fullFrame() }
        if visits(pane) { return visitFrame(panel) }
        if pane == .page, peek != nil, !panel.handled { return besidePresence(pageSize()) }
        guard let spot = standing(pane)?.spot ?? panel.given else {
            let start = defaultFrame(pane, size: panel.whole)
            return pane == .work ? clear(start, of: panel, desk: HUDDesk.read()) : start
        }
        if case .own = pane, standing(pane)?.sized != true {
            let width = spot.placed().width
            return spot.placed(NSSize(width: width, height: hugged(panel, spot, width: width)))
        }
        guard !HUDPanel.resizable(pane) else { return spot.placed() }
        let frame = spot.placed()
        return spot.placed(panel.whole, up: growth(pane, frame: frame, edges: spot.edgeSet, in: spot.visible ?? frame))
    }

    func landed(_ panel: HUDPanel) {
        frames[panel.pane] = panel.frame
        if panel.pane == .presence {
            if !folded(panel), let visible = Self.screen(containing: panel.frame)?.visibleFrame {
                growth(.presence, frame: panel.frame, edges: Self.edges(of: panel.frame), in: visible)
            }
            smallFollowsCard()
            visitFollowsCard()
        }
        if panel.pane == .chat { hugChatSoon() }
        if panel.pane == .page { smallMakesWay() }
        if case .own = panel.pane { hug(panel) }
        regrow()
        judgeSeen()
        HUDTouch.shared.follow()
    }

    func screensChanged() {
        guard isOn else { return }
        smallPath = nil
        for panel in visiblePanels { panel.endHand() }
        settleOrbs()
        let open = visiblePanels.filter { !folded($0) }
        for panel in open.sorted(by: { $0.pane == .presence && $1.pane != .presence }) { settle(panel) }
        hugChatSoon()
        placesMoved()
        judgeCover()
    }

    func raised(_ pane: HUDPane) {
        guard isOn, order.last != pane.key else { return }
        order.removeAll { $0 == pane.key }
        order.append(pane.key)
        saveLayout()
        judgeSeen()
    }

    func rank(_ panel: HUDPanel) -> Int { order.firstIndex(of: panel.pane.key) ?? -1 }

    func layer(_ panel: HUDPanel) {
        let mine = rank(panel)
        let above = visiblePanels.filter { $0 !== panel && rank($0) > mine }.min { rank($0) < rank($1) }
        if let above { panel.order(.below, relativeTo: above.windowNumber) } else { front(panel) }
    }

    func front(_ panel: HUDPanel) {
        if WindowSuccession.shared.seated { panel.orderFrontRegardless() } else { WindowSuccession.shared.stand(panel) }
    }

    func seat(_ panel: HUDPanel) {
        HUDMotion.arrive(panel) { layer(panel) }
        HUDTouch.shared.follow()
    }

    func saveLayout() {
        guard isOn, !layoutUnreadable else { return }
        HUDLayout(panes: standings, chatFolded: chat != .full, locked: HUDMotion.locked,
                  order: order).trued.save()
    }
}
