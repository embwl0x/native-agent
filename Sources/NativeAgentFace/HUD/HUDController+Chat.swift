import AppKit
import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `HUDController+Chat.swift` | HUD chat sizes (Small keeps its preferred size and fits its grip, spacer, composer and any measured exchange to the destination display), placement beside the card, folding, keyboard handoff and the link to the first waiting answer. Only a summons or an explicit show opens chat. |

struct HUDHandOver {
    let id = UUID()
    let session: String
    let thing: InHand?
    let files: [String]

    @MainActor func matches(_ place: String, in model: AppModel) -> Bool {
        guard session.isEmpty || session == place else { return false }
        if let thing { return model.hands[place].thing == thing }
        return files.isEmpty || model.chatPendingAttachments[place]?.contains { files.contains($0.id) } == true
    }
}

struct HUDHeard: Equatable {
    var session: String
    var waiting: HUDReply?
}

struct HUDReply: Equatable {
    let turn: String
    let message: String

    init(_ row: HeldRow) {
        turn = row.metadata?.turnTraceId ?? row.id
        message = row.id
    }
}

extension HUDController {
    private static let gap: CGFloat = 8
    private static let ceiling: CGFloat = 0.45

    func showChat(focus: Bool = false) {
        guard isOn else { return }
        if chat == .away { return setChat(chatRest ?? .small, focus: focus) }
        if let panel = panels[.chat] { present(panel) }
        if focus { takeKeys() }
    }

    func showAnswer(_ shown: HUDReply) {
        guard let reply = replyWaiting, reply == shown, let session = heard?.session else { return }
        if NSWorkspace.shared.isVoiceOverEnabled {
            showChat()
            NSApp.activate()
            panels[.chat]?.makeKey()
            chatTranscript.reveal(TranscriptReveal(session: session, message: reply.message, readAnswer: true, answerTurn: reply.turn))
        } else {
            showChat(focus: true)
            chatTranscript.reveal(TranscriptReveal(session: session, message: reply.message))
        }
    }

    private var fullRests: Bool { standings[HUDPane.chat.key]?.folded == true }

    var chatRest: HUDChat? { fullRests ? .full : standings[Self.smallChat]?.folded == true ? .small : nil }

    var smallVisits: Bool { chat == .small && (fullRests || standings[Self.smallChat] == nil) }

    private var cardBound: Bool { smallVisits && !fullRests }

    func keepSmall() { setChat(.small, focus: true, kept: true) }

    func setChat(_ size: HUDChat, focus: Bool = false, kept: Bool = false) {
        guard isOn else { return }
        guard size != .away else { return fold() }
        if size != chat { panels[.chat]?.endHand() }
        guard size != chat else { return }
        let was = chat, rested = was == .away ? chatRest : nil
        let panel = panels[.chat].flatMap { $0.isVisible ? $0 : nil }
        let resume = rested != nil || chatPutAway || replyWaiting != nil
        chatPutAway = false
        chat = size
        if size == .full {
            standings[HUDPane.chat.key]?.folded = nil
            standings[Self.smallChat]?.folded = nil
            smallPath = nil
            smallSize = nil
        } else {
            standings[Self.smallChat]?.folded = nil
            if kept { standings[HUDPane.chat.key]?.folded = nil }
            smallRight = nil
        }
        saveLayout()
        if was == .away, size == .small, !resume, let session = appModel?.activeChatSessionId {
            chatTranscript.standAtNewest(in: session, on: nil)
        }
        if size == .small, let standing = panels[.chat] {
            growSmall(on: standing, at: smallFrame())
        }
        if let panel, rested != nil {
            present(panel, yielding: !focus)
            HUDMotion.fold(panel, away: false, to: drawn(panel))
            settleOrbs()
        } else {
            if was == .away { show(.chat, yielding: !focus) }
            if let panel { settle(panel) }
        }
        if focus { takeKeys() }
        RendererProtection.shared.publish()
        hugChatSoon()
    }

    func fold() {
        guard isOn, chat != .away else { return }
        let panel = panels[.chat]
        let held = panel?.isKeyWindow == true
        panel?.endHand()
        let size = panel.map { resting($0) }?.size ?? smallFrame().size
        if chat == .full {
            let at = fullFrame()
            var full = standings[HUDPane.chat.key] ?? HUDStanding(spot: HUDSpot(at, on: Self.screen(containing: at)))
            full.fold(from: size)
            standings[HUDPane.chat.key] = full
        } else if !fullRests {
            standings[Self.smallChat]?.fold(from: size)
        }
        smallPath = nil
        chatPutAway = true
        chat = .away
        chatTyping = false
        handedOver = nil
        saveLayout()
        if chatRest != .small { smallSize = nil }
        if let panel, chatRest != nil {
            rest(panel)
        } else if let panel {
            panel.keepFocus()
            panel.lift.anchor = cardward(panel.paneFrame)
            putAway(panel)
        }
        if held, let panel { handOn(from: panel) }
        RendererProtection.shared.publish()
    }

    func summon() -> HUDChat? {
        guard isOn else { return nil }
        if chat != .away, panels[.chat]?.isKeyWindow == true || chatTyping, !typed {
            fold()
        } else {
            comeToChat()
        }
        return chat
    }

    private func comeToChat() {
        ApplicationLifetime.shared.personChose()
        closePlaces()
        showChat(focus: true)
    }

    func takeHandOver(avoiding subject: CGRect?) -> HUDChat {
        if let subject, chat == .away, chatRest == nil, standings[Self.smallChat] == nil, !HUDMotion.locked, let card {
            let target = NSRect(x: subject.minX, y: Self.primaryTop - subject.maxY, width: subject.width, height: subject.height)
            let reach = NSSize(width: smallOpeningSize.width, height: highest(in: card.visible))
            if let path = beside(reach, keeping: nil, past: [.presence, .chat], avoiding: target) {
                smallPath = (path.frame, card.glass.midY < card.visible.midY)
            }
        }
        comeToChat()
        return chat
    }

    func sentFromChat(_ id: UUID, returning: Bool) {
        guard handedOver?.id == id else { return }
        handedOver = nil
        guard returning, let panel = panels[.chat], panel.isKeyWindow else { return }
        handOn(from: panel)
    }

    func smallMakesWay() {
        chatOwesWay = false
        guard cardBound, let panel = panels[.chat], panel.isVisible, !HUDMotion.leaving(panel), !panel.inHand else { return }
        guard NSEvent.pressedMouseButtons == 0 else { return chatOwesWay = true }
        smallPath = nil
        settle(panel)
    }

    private func takeKeys() {
        NSApp.activate()
        panels[.chat]?.makeKey()
        if panels[.chat]?.returnFocus(typing: true) != true { chatTyping = true }
    }

    func cameForward(_ app: NSRunningApplication?) {
        guard let app, app != .current, app.processIdentifier != getppid() else { return }
        frontApp = app
        keyed = []
    }

    func handOn(from panel: HUDPanel) {
        keyed.removeAll { $0 === panel }
        let visible = visiblePanels
        if let next = keyed.last(where: { held in held.canBecomeKey && visible.contains { $0 === held } }) { return next.makeKey() }
        guard NSApp.isActive, let app = frontApp, !app.isTerminated else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
    }

    var typed: Bool { hasDraft(includingListening: true) }

    func hasDraft(includingListening: Bool) -> Bool {
        guard let appModel else { return false }
        let draft = appModel.composerDraft(for: appModel.activeChatSessionId)
        return draft.hasVisibleText || (includingListening && draft.voiceInput.isListening)
            || appModel.chatPendingAttachments[appModel.activeChatSessionId]?.isEmpty == false
    }

    func enlarges(at point: NSPoint, in panel: HUDPanel) -> Bool {
        guard panel.pane == .chat, chat == .small, let content = panel.contentView,
              let view = content.hitTest(content.superview?.convert(point, from: nil) ?? point),
              let reader = chatTranscript.controller,
              view === reader.textView || view === reader.scrollView || view === reader.clip else { return false }
        let origin = reader.textView.textContainerOrigin, local = reader.textView.convert(point, from: nil)
        let place = CGPoint(x: local.x - origin.x, y: local.y - origin.y)
        guard let fragment = reader.layout.textLayoutFragment(for: place), fragment.layoutFragmentFrame.contains(place) else { return true }
        let frame = fragment.layoutFragmentFrame
        return !fragment.textLineFragments.contains {
            $0.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY).contains(place)
        }
    }

    private var card: (glass: NSRect, visible: NSRect)? {
        guard let panel = panels[.presence] else { return nil }
        var glass = resting(panel).insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin)
        let height = placesCard > 0 && !folded(panel) ? placesCard : glass.height
        if !growsUp.contains(.presence) { glass.origin.y = glass.maxY - height }
        glass.size.height = height
        return Self.screen(containing: glass).map { (glass, $0.visibleFrame) }
    }

    func cardward(_ frame: NSRect) -> UnitPoint {
        guard let card, frame.width > 0, frame.height > 0 else { return .center }
        return UnitPoint(x: min(max((card.glass.midX - frame.minX) / frame.width, 0), 1),
                         y: min(max((frame.maxY - card.glass.midY) / frame.height, 0), 1))
    }

    func highest(in visible: NSRect) -> CGFloat { (visible.height * Self.ceiling).rounded(.down) + 2 * HUDPanel.margin }

    private var smallOpeningSize: NSSize {
        if let smallSize { return smallSize }
        let saved = standings[Self.smallChat]
        if let saved, saved.sized == true { return saved.spot.frame.size }
        let margin = 2 * HUDPanel.margin
        return NSSize(width: saved?.spot.frame.width ?? HUDPanel.chatGlass.width + margin, height: HUDPanel.smallest + margin)
    }

    private func smallFrame(_ preferred: NSSize) -> NSRect {
        let rests = fullRests ? standings[HUDPane.chat.key]?.orb : standings[Self.smallChat]?.spot
        let visible = rests?.visible ?? card?.visible ?? pageVisible()
        let size = NSSize(width: min(preferred.width, visible.width), height: min(preferred.height, highest(in: visible)))
        if let smallPath {
            let frame = smallPath.frame
            return NSRect(x: frame.minX, y: smallPath.up ? frame.minY : frame.maxY - size.height, width: frame.width, height: size.height)
        }
        guard let rests else { return besideCard(size) ?? besidePresence(size) }
        let spot = fullRests ? HUDSpot(NSRect(origin: .zero, size: size), edges: [], on: rests.home).following(rests) : rests
        let at = spot.placed()
        return spot.placed(size, up: at.midY < visible.midY)
    }

    func smallFrame() -> NSRect { smallFrame(smallOpeningSize) }

    func besideCard(_ size: NSSize) -> NSRect? {
        guard let beside = beside(size, keeping: smallRight, past: [.presence, .chat]) else { return nil }
        smallRight = beside.right
        return pastPage(beside.frame, right: beside.right)
    }

    private func pastPage(_ frame: NSRect, right: Bool) -> NSRect {
        guard let card, let panel = panels[.page], panel.isVisible, !HUDMotion.leaving(panel), !folded(panel) else { return frame }
        let margin = HUDPanel.margin, visible = card.visible, page = glass(panel)
        let up = card.glass.midY < visible.midY, height = max(frame.height, highest(in: visible))
        let over = { (at: NSRect) in
            let whole = NSRect(x: at.minX, y: up ? at.minY : at.maxY - height, width: at.width, height: height)
            return whole.insetBy(dx: margin, dy: margin).intersects(page)
        }
        guard over(frame) else { return frame }
        let beyond = { (glass: NSRect, right: Bool) in
            NSRect(x: right ? glass.maxX + Self.gap - margin : glass.minX - Self.gap + margin - frame.width,
                   y: frame.minY, width: frame.width, height: frame.height)
        }
        let spots = [beyond(page, right), beyond(card.glass, !right), beyond(page, !right)]
        return spots.first { !over($0) && $0.minX + margin >= visible.minX && $0.maxX - margin <= visible.maxX }
            .map { WindowFrame.fit($0, in: visible) } ?? WindowFrame.fit(spots[0], in: visible)
    }

    func beside(_ size: NSSize, keeping side: Bool?, past: Set<HUDPane>, avoiding target: NSRect? = nil) -> (frame: NSRect, right: Bool)? {
        guard let card else { return nil }
        let margin = HUDPanel.margin
        let visible = card.visible, reach = highest(in: visible)
        let up = card.glass.midY < visible.midY
        let frame = { (height: CGFloat, right: Bool) in
            NSRect(x: right ? card.glass.maxX + Self.gap - margin : card.glass.minX - Self.gap + margin - size.width,
                   y: up ? card.glass.minY - margin : card.glass.maxY + margin - height, width: size.width, height: height)
        }
        if let side { return (WindowFrame.fit(frame(size.height, side), in: visible), side) }
        let roomier = visible.maxX - card.glass.maxX >= card.glass.minX - visible.minX
        let taken = visiblePanels.filter { !past.contains($0.pane) }.map { glass($0) }
        let sides = [roomier, !roomier].compactMap { side -> (frame: NSRect, right: Bool)? in
            let proposed = frame(reach, side)
            guard proposed.minX + margin >= visible.minX, proposed.maxX - margin <= visible.maxX else { return nil }
            let fitted = WindowFrame.fit(proposed, in: visible)
            guard !card.glass.intersects(fitted.insetBy(dx: margin, dy: margin)) else { return nil }
            return (fitted, side)
        }
        let obstacles = taken + [target].compactMap { $0 }
        let clear = sides.first { side in
            let glass = side.frame.insetBy(dx: margin, dy: margin)
            return !obstacles.contains { $0.intersects(glass) }
        }
        if target != nil {
            if let clear { return clear }
            var nearest: (frame: NSRect, right: Bool, distance: CGFloat)?
            for side in sides {
                guard let spot = Self.free(side.frame, in: visible, avoiding: obstacles, vertical: true) else { continue }
                let distance = abs(spot.minY - side.frame.minY)
                if distance < (nearest?.distance ?? .infinity) { nearest = (spot, side.right, distance) }
            }
            return nearest.map { ($0.frame, $0.right) }
        }
        let right = clear?.right ?? roomier
        return (WindowFrame.fit(frame(size.height, right), in: visible), right)
    }

    func smallReach(_ target: NSRect) -> NSRect {
        guard let visible = Self.screen(containing: target)?.visibleFrame else { return target }
        let height = highest(in: visible)
        guard target.height < height else { return target }
        return target.union(smallFrame(NSSize(width: target.width, height: height)))
    }

    func hugChat() {
        guard isOn, chat == .small, let panel = panels[.chat], panel.lift.pane.shown, !staging(.chat), !HUDMotion.leaving(panel), !panel.inHand else { return }
        if growSmall(on: panel, at: resting(panel)) { settle(panel) }
    }

    @discardableResult
    private func growSmall(on panel: HUDPanel, at frame: NSRect) -> Bool {
        guard let visible = Self.screen(containing: frame)?.visibleFrame else { return false }
        let most = highest(in: visible)
        var preferred = smallOpeningSize
        guard preferred.height < most else { return false }
        let top = HUDChatPane.grip + HUDChatPane.spacer + 2 * HUDPanel.margin
        var height = top + chatComposer
        if height < most, let reader = chatTranscript.controller, reader.textView.window === panel,
           reader.sessionID == appModel?.activeChatSessionId,
           abs(reader.scrollView.frame.width + 2 * HUDPanel.margin - frame.width) < 1 {
            height = top + reader.restingTop + max(reader.scrollView.contentInsets.bottom, chatComposer)
            if height < most { height += reader.lastExchange(within: most - height) }
        }
        let demand = min(height.rounded(.up), most)
        guard demand > preferred.height else { return false }
        preferred.height = demand
        smallSize = preferred
        return demand > frame.height
    }

    func hugChatSoon() {
        guard chat == .small, !chatHugs, panels[.chat]?.lift.pane.shown == true, !staging(.chat) else { return }
        chatHugs = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                HUDController.shared.chatHugs = false
                HUDController.shared.hugChat()
                HUDController.shared.judgeReading()
            }
        }
    }

    func chatResized(to frame: NSRect) {
        smallSize = frame.size
        guard let visible = Self.screen(containing: frame)?.visibleFrame, frame.height > highest(in: visible) else { return }
        chat = .full
        smallSize = nil
        standings[HUDPane.chat.key]?.folded = nil
    }

    func smallFollowsCard() {
        guard cardBound, let panel = panels[.chat], panel.isVisible, !HUDMotion.leaving(panel), !panel.inHand else { return }
        smallRight = nil
        settle(panel)
    }

    func hear(_ now: HUDHeard) {
        let before = heard
        heard = now
        guard isOn else { return }
        if before?.session != now.session {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if HUDController.shared.chat == .away { HUDController.shared.panels[.chat]?.settleLayout() }
                }
            }
        }
        judgeReading()
    }
}

extension TranscriptDocumentController {
    func lastExchange(within limit: CGFloat) -> CGFloat {
        guard !pendingOpen, let last = shown.blocks.indices.last else { return 0 }
        let end = start(last) + lengths[last]
        var first = shown.blocks.lastIndex { $0.role == "user" } ?? 0
        while first > 0, shown.blocks[first - 1].messageID == shown.blocks[first].messageID { first -= 1 }
        let sending = appModel?.chatSent[sessionID]?.contains(where: \.isGoing) == true
        guard let begin = location(at: storage.length > end && sending ? end + 1 : start(first)) else { return 0 }
        var covered: CGFloat = 0
        _ = layout.enumerateTextLayoutFragments(from: content.documentRange.endLocation, options: [.reverse, .ensuresLayout]) { fragment in
            guard fragment.rangeInElement.location.compare(begin) != .orderedAscending else { return false }
            covered += fragment.layoutFragmentFrame.height
            return covered < limit
        }
        return covered + turnLineHeight + 2 * textView.textContainerInset.height
    }
}
