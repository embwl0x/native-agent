import AppKit
import NativeAgentShared
// Blueprint: | `HUDController+Folding.swift` | A pane put aside without closing it: folded to an orb at its own spot, its content kept and told it is out of sight, the keyboard it held handed on and, when the user unfolds it, taken back, and unfolded into the same view, scroll, words and focus where it stood; what Escape does, nearest first (the drag, resize or arranging, the sheet of the window it was pressed in, then `FaceEscapes`' one order, open places, and folding that window last, or putting a view that came out of the card back in it, a field that is typed in having first say); and what each pane calls itself, the page it reads (`ownPage`) and whether something in it waits on the user |

extension HUDController {
    private static let escapeKey: UInt16 = 53

    func folded(_ panel: HUDPanel) -> Bool {
        panel.pane == .chat ? chat == .away && chatRest != nil : standing(panel.pane)?.folded == true
    }

    func foldable(_ pane: HUDPane) -> Bool {
        switch pane {
        case .palette: false
        case .page: peek == nil
        case .own: !visits(pane)
        default: true
        }
    }

    func fold(_ pane: HUDPane) {
        if pane == .chat { return fold() }
        guard isOn, foldable(pane), let panel = panels[pane], panel.isVisible, panel.opening == nil, !HUDMotion.leaving(panel), !folded(panel)
        else { return }
        panel.endHand()
        if pane == .presence, placesOpen { closePlaces() }
        let at = resting(panel), held = panel.isKeyWindow
        var standing = standings[pane.key] ?? HUDStanding(spot: HUDSpot(at, on: Self.screen(containing: at)))
        standing.fold(from: at.size)
        standings[pane.key] = standing
        saveLayout()
        rest(panel)
        if held { handOn(from: panel) }
        RendererProtection.shared.publish()
    }

    func rest(_ panel: HUDPanel) {
        panel.keepFocus()
        HUDMotion.fold(panel, away: true, to: drawn(panel))
        panel.drew(why: "the user has folded it to an orb")
    }

    func unfold(_ pane: HUDPane, keys: Bool = true) {
        if pane == .chat { return setChat(chatRest ?? .small, focus: true) }
        guard isOn, let panel = panels[pane], folded(panel) else { return }
        standings[pane.key]?.folded = nil
        saveLayout()
        let target = drawn(panel)
        raised(pane)
        panel.orderFrontRegardless()
        HUDMotion.fold(panel, away: false, to: target)
        if keys, panel.heldKeys {
            NSApp.activate()
            panel.makeKey()
        }
        panel.returnFocus()
        RendererProtection.shared.publish()
    }

    func escape(_ key: UInt16, in window: NSWindow?) -> Bool {
        guard key == Self.escapeKey else { return false }
        if ViewCarry.cancel() || RowCarry.cancel() || visiblePanels.contains(where: { $0.cancelHand() }) { return true }
        guard let panel = window as? HUDPanel, panel.pane != .palette, panel.attachedSheet == nil else { return false }
        let text = panel.firstResponder as? NSTextView
        if let top = stages[panel.pane]?.top {
            if text?.hasMarkedText() == true { return false }
            top.close()
            return true
        }
        switch FaceEscapes.press(in: panel) {
        case .taken: return true
        case .typed: return false
        case .free: break
        }
        if text != nil, !(panel.pane == .chat && chat == .small), !(panel.pane == .page && peek != nil && placesOpen) { return false }
        return escapes(panel)
    }

    func escapes(_ panel: HUDPanel) -> Bool {
        if placesOpen, panel.pane != .chat || chat != .small {
            closePlaces()
            return true
        }
        if visits(panel.pane) {
            sendBack()
            return true
        }
        guard foldable(panel.pane), !folded(panel) else { return false }
        fold(panel.pane)
        return true
    }

    func title(of pane: HUDPane) -> String {
        guard let appModel else { return "" }
        switch pane {
        case .presence: return appModel.agentDisplayName
        case .palette: return "Command palette"
        case .chat:
            if case .available(let title)? = appModel.chatTitle(appModel.activeChatSessionId) { return title }
            return "Chat"
        case .work:
            switch work {
            case .make?: return "Make"
            case .sense?: return "Sense"
            default: return "Look"
            }
        case .own(let key):
            let page = ownPage(pane) ?? key
            return appModel.face.slot(.page(page)).select("hud.title", as: PartFaceSnapshot.self) { $0?.face?.title } ?? (page == key ? "Pane" : page)
        case .page:
            switch shown {
            case .place(let row)?: return ShellPageWords(appModel, pages: [row]).title(row)
            case .contact(let id)?:
                return appModel.face.slot(.contacts).select("label." + id, as: ContactsFace.self) { $0?.contacts.first { $0.id == id }?.label } ?? id
            case .helper(let id)?:
                return appModel.face.slot(.helpers).select("name." + id, as: HelpersFace.self) { $0?.rows.first { $0.id == id }?.title } ?? id
            case nil: return ""
            }
        }
    }

    func ownPage(_ pane: HUDPane) -> String? {
        guard case .own(let key) = pane else { return nil }
        return key.hasPrefix(Self.keptPrefix) ? String(key.dropFirst(Self.keptPrefix.count)) : key
    }

    func waits(_ pane: HUDPane) -> Bool {
        guard let appModel else { return false }
        switch pane {
        case .presence: return appModel.waitsOnPerson(in: appModel.activeChatSessionId)
        case .chat:
            return appModel.turnPart("hud.orbWaits", for: appModel.activeChatSessionId) { AgentActivity.turn($0)?.kind == .needsYou }
        case .own(let key):
            return appModel.face.slot(.page(ownPage(pane) ?? key)).select("hud.orbWaits", as: PartFaceSnapshot.self) { snapshot in
                snapshot?.drawnFace?.sections.contains { $0.style == .waiting && !$0.allRows.isEmpty } == true
            }
        case .page:
            guard case .place(.item(.activity))? = shown else { return false }
            return appModel.waitingOnPerson == true
        case .work, .palette: return false
        }
    }
}
