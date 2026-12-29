import AppKit
import NativeAgentShared
// Blueprint: | `HUDController+Watch.swift` | Live watch lines on the card. A press brings out one measured view until dismissed or taken out. Only the showing drawn answers a dismissal. Done and calm lines count as read while in sight. |

extension HUDController {
    var visitPanel: HUDPanel? { visit.flatMap { $0.taken ? nil : panels[.own($0.page)] } }

    func visits(_ pane: HUDPane) -> Bool {
        guard case .own(let page) = pane, let visit else { return false }
        return visit.page == page && !visit.taken
    }

    func watch(_ page: String) {
        if !watches.contains(where: { $0.page == page }) { watches.append(HUDWatch(page: page)) }
    }

    func unwatch(_ page: String) {
        sights[.line(page)] = nil
        rest(.line(page))
        lines[page] = nil
        calmRead.remove(page)
        if watches.contains(where: { $0.page == page }) { watches.removeAll { $0.page == page } }
        if visit?.page == page { endVisit() }
    }

    func keepVisit(_ page: String) {
        guard let panel = visitPanel, panel.pane == .own(page), panel.opening == nil else { return }
        let frame = resting(panel)
        standings[page] = HUDStanding(spot: HUDSpot(frame, on: Self.screen(containing: frame)))
        saveLayout()
    }

    private func endVisit() {
        if let panel = visitPanel { panel.given = HUDSpot(resting(panel), on: Self.screen(containing: resting(panel))) }
        sights[.visit] = nil
        visit = nil
        visitRight = nil
    }

    func hear(_ now: [String: HUDWatched], drawn: [String: HUDWatched]) {
        guard isOn else { return }
        linesDrawn = drawn
        for at in watches.indices.reversed() {
            let page = watches[at].page
            guard let line = now[page] else { lines[page]?.readable = false; continue }
            if line.host == .card {
                if !watches[at].seated { watches[at].seated = true }
            } else if watches[at].seated {
                if line.host == .desktop { keepVisit(page) }
                unwatch(page)
                continue
            }
            if lines[page]?.showing != line.showing {
                calmRead.remove(page)
            }
            if !line.line.calm { calmRead.remove(page) }
            lines[page] = line
        }
        judgeLines()
    }

    func toggleLine(_ page: String) {
        let out = visit?.page
        if visit != nil { sendBack() }
        if out != page { come(page) }
    }

    private func come(_ page: String) {
        guard isOn, visit == nil, let appModel, let line = lines[page], let parts = PageFaceKey.paneParts(page) else { return }
        let pane = HUDPane.own(page)
        if let leaving = panels[pane], HUDMotion.leaving(leaving) { panels[pane] = nil }
        let visit = HUDVisit(page: page, showing: line.showing, tone: line.readable ? line.line.tone : nil)
        self.visit = visit
        rest(.line(page))
        let panel = panels[pane] ?? make(pane, appModel: appModel)
        let opening = HUDPanel.Opening(ask: ViewTakeOut.ask(parts))
        panel.opening = opening
        panel.setFrame(drawn(panel), display: false)
        if !panel.isVisible { HUDMotion.wait(panel) }
        Task { await comeOut(panel, visit, opening.id) }
    }

    func visitShows(_ showing: String, in panel: HUDPanel) {
        guard panel === visitPanel, var now = visit, now.showing != showing else { return }
        (now.showing, now.tone) = (showing, nil)
        visit = now
    }

    private func comeOut(_ panel: HUDPanel, _ visit: HUDVisit, _ opening: UUID) async {
        panel.settleLayout()
        var shown: String?
        while panel.opening?.id == opening, let now = self.visit, now.id == visit.id, now.showing != shown {
            shown = now.showing
            let failure = await panel.drawn(now.showing) { hug(panel) }
            if failure != nil, panel.opening?.id == opening, self.visit?.showing == now.showing {
                panel.drawing?.watch = nil
            }
        }
        guard panel.opening?.id == opening else { return }
        panel.opening = nil
        guard isOn, panels[panel.pane] === panel, self.visit?.id == visit.id else {
            if panels[panel.pane] === panel { close(panel.pane) }
            return
        }
        panel.setFrame(drawn(panel), display: true)
        frames[panel.pane] = panel.frame
        panel.lift.anchor = cardward(panel.paneFrame)
        present(panel, yielding: true)
        hug(panel)
        RendererProtection.shared.publish()
    }

    @discardableResult
    func judgeVisit() -> ViewLine? {
        rest(.visit)
        guard isOn, let visit, let panel = visitPanel else { return nil }
        visitCovered = covered(panel)
        guard panel.opening == nil, panel.undrawable == nil, shows(panel), !visitCovered, !panel.lift.away,
              !staging(panel.pane), panel.attachedSheet == nil, HUDMotion.arrival(panel) == nil,
              let drawing = panel.drawing, let line = drawing.watch, line.showing == visit.showing,
              line.host == .card, line.readable, line.line.unavailable != true, lines[visit.page] == line,
              abs(drawing.width - glass(panel).width) < 1, drawing.head <= glass(panel).height,
              reads(.visit, line) else { return nil }
        return line.line
    }

    func sendBack() {
        guard let visit, !visit.taken else { return }
        guard let line = judgeVisit() else { return goBack(nil) }
        goBack(line.calm ? .sentBack(line, was: visit.tone ?? line.tone) : .read(line))
    }

    private func goBack(_ answer: ViewAsk?) {
        guard let visit, !visit.taken else { return }
        let panel = visitPanel, held = panel?.isKeyWindow == true
        endVisit()
        if let answer { say(answer, of: visit.page, showing: visit.showing) }
        if let panel {
            panel.keepFocus()
            panel.lift.anchor = cardward(panel.paneFrame)
            close(panel.pane)
            if held { handOn(from: panel) }
        }
        RendererProtection.shared.publish()
        judgeLines()
    }

    private func say(_ ask: ViewAsk, of page: String, showing: String) {
        guard let appModel, let parts = PageFaceKey.paneParts(page) else { return }
        let line = lines[page].flatMap { $0.showing == showing ? $0 : nil }
        let view = ShownView(pane: parts.id, showing: showing, title: line?.title ?? "")
        Task {
            switch try? await appModel.client.act(.sightView(session: parts.session, view: view, ask: ask)) {
            case nil, .failed?, .refused?: break
            default: return
            }
            guard lines[page]?.showing == showing else { return }
            calmRead.remove(page)
        }
    }

    func judgeLines() {
        judgeVisit()
        var waiting = Set(readings.keys)
        defer { for thing in waiting { rest(thing) } }
        guard isOn, !watches.isEmpty, let card = panels[.presence] else { return }
        cardCovered = covered(card)
        guard shows(card), !cardCovered, !card.lift.away, placesHolds.isEmpty, let visible = cardScreen?.visibleFrame else { return }
        guard visible.contains(glass(card)) else { return }
        for (page, line) in linesDrawn where visit?.page != page {
            guard line == lines[page], line.host == .card, line.readable, line.line.tone == .done || line.line.calm && !calmRead.contains(page) else { continue }
            waiting.remove(.line(page))
            guard reads(.line(page), line) else { continue }
            if line.line.calm { calmRead.insert(page) }
            say(.read(line.line), of: page, showing: line.showing)
        }
    }

    var visitHeight: CGFloat { highest(in: cardScreen?.visibleFrame ?? pageVisible()) }

    func visitFrame(_ panel: HUDPanel) -> NSRect {
        let margin = 2 * HUDPanel.margin, width = ownSize("").width
        let least = HUDPanel.minSize(panel.pane).height
        let glass = panel.drawing.flatMap { abs($0.width - (width - margin)) < 1 ? $0.glass : nil } ?? least
        let size = NSSize(width: width, height: min(max(glass, least) + margin, visitHeight))
        guard let beside = beside(size, keeping: visitRight, past: [.presence, panel.pane]) else { return besidePresence(size) }
        visitRight = beside.right
        return beside.frame
    }

    func visitFollowsCard() {
        guard let panel = visitPanel, panel.opening == nil, panel.isVisible, !HUDMotion.leaving(panel), !panel.inHand else { return }
        settle(panel)
    }

    func takesVisit(_ panel: HUDPanel) {
        guard case .own(let page) = panel.pane, var taking = visit, taking.page == page, !taking.taken, let appModel,
              let parts = PageFaceKey.paneParts(page) else { return }
        taking.taken = true
        visit = taking
        let levers = ViewLevers(appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self)?.levers ?? [])
        Task {
            if await ViewTakeOut.act(levers.out, on: page, levers: levers, appModel: appModel) {
                return WorkPaneState.shared.hold(parts.id, in: parts.session)
            }
            guard visit?.id == taking.id else { return }
            visit?.taken = false
            standings[page] = nil
            saveLayout()
            settle(panel)
        }
    }
}
