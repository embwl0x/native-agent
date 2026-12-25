// Blueprint: | `HUDController+Page.swift` | What the HUD's page and Work panes show: a place chosen, peeked from the places while the pointer is on them (chosen from anywhere else it is the page, and stays) or navigated to by the user or the agent, and their closing; a folded page is never peeked into |

import AppKit
import NativeAgentShared

extension HUDController {
    func choose(_ surface: ShellSurface, pages: [ShellRailRow]) {
        ApplicationLifetime.shared.personChose()
        guard surface != .chat, let row = surface.opening(pages, last: lastPlaces[surface]) else { return showChat(focus: true) }
        open(.place(row))
    }

    func choose(_ row: ShellRailRow) {
        if peekActed, let shown = Self.shown(row), movesPeek(to: shown) { return }
        ApplicationLifetime.shared.personChose()
        guard let row = Self.shown(row) else { return }
        open(.place(row))
    }

    func open(_ next: HUDPage) {
        guard isOn else { return }
        if next == .place(.item(.chat)) {
            showChat()
            return paletteLands(on: .chat)
        }
        if case .place(.page(let id)) = next, standings[Self.keptPrefix + id] != nil {
            show(.own(Self.keptPrefix + id))
            if placesKept { closePlaces() }
            return RendererProtection.shared.publish()
        }
        if case .place(let row) = next, let surface = row.surface { lastPlaces[surface] = row }
        let aside = placesKept || (placesOpen && over(NSEvent.mouseLocation) == nil)
        if placesOpen, !aside, case .place = next, next != page {
            peek = next
            peekActed = true
            presentPage()
            return RendererProtection.shared.publish()
        }
        page = next
        peek = nil
        presentPage()
        if case .place = next, aside { closePlaces() }
        RendererProtection.shared.publish()
    }

    func open(thread: ShellPane) {
        switch appModel?.openingRun(of: thread) ?? thread {
        case .agent: showChat(focus: true)
        case .contact(let id): open(HUDPage.contact(id))
        case .helper(let id, _): open(HUDPage.helper(id))
        }
    }

    func closePage() {
        parting = shown
        page = nil
        peek = nil
        close(.page)
        RendererProtection.shared.publish()
    }

    func showWork(_ tab: WorkPaneTab) {
        guard isOn else { return }
        work = tab
        show(.work)
        RendererProtection.shared.publish()
    }

    func closeWork() {
        guard isOn else { return }
        close(.work)
        RendererProtection.shared.publish()
    }

    func peekPlace(_ surface: ShellSurface, pages: [ShellRailRow]) {
        guard isOn, placesOpen, !editingPage, !staging(.page), panels[.page]?.lift.away != true else { return }
        guard surface != .chat, let row = surface.opening(pages, last: lastPlaces[surface]), row != .item(.chat),
              HUDPage.place(row) != page else { return endPeek() }
        guard self.peek != .place(row) else { return }
        self.peek = .place(row)
        peekActed = false
        presentPage()
        RendererProtection.shared.publish()
    }

    func actedInPeek() {
        if peek != nil { peekActed = true }
    }

    func movesPeek(to row: ShellRailRow) -> Bool {
        guard peek != nil, placesOpen, over(NSEvent.mouseLocation) != nil, row != .item(.chat) else { return false }
        if case .page(let id) = row, standings[Self.keptPrefix + id] != nil { return false }
        peek = HUDPage.place(row) == page ? nil : .place(row)
        if peek == nil { peekActed = false }
        presentPage()
        RendererProtection.shared.publish()
        return true
    }

    func endPeek() {
        guard let peek else { return }
        self.peek = nil
        peekActed = false
        guard page == nil else { return }
        parting = peek
        close(.page)
        RendererProtection.shared.publish()
    }

    func presentPage() {
        parting = nil
        show(.page)
    }

    func open(_ destination: NativeAgentNavigationDestination) -> Bool {
        if case .thread(let thread) = destination {
            open(thread: thread)
            return true
        }
        guard let row = Self.row(for: destination) else { return false }
        if peekActed, movesPeek(to: row) { return true }
        open(.place(row))
        return true
    }

    func go(to destination: NativeAgentNavigationDestination) -> HUDPane? {
        guard isOn else { return nil }
        if case .ownPage(let id) = destination, standings[Self.keptPrefix + id] != nil {
            let pane = HUDPane.own(Self.keptPrefix + id)
            show(pane, yielding: true)
            RendererProtection.shared.publish()
            return pane
        }
        guard let row = Self.row(for: destination) else { return nil }
        if row == .item(.chat) {
            showChat()
            return .chat
        }
        if let surface = row.surface { lastPlaces[surface] = row }
        page = .place(row)
        peek = nil
        peekActed = false
        parting = nil
        show(.page, yielding: true)
        RendererProtection.shared.publish()
        return .page
    }

    func inView(_ pane: HUDPane) -> Bool {
        guard isOn, !asleep, let panel = panels[pane], panel.isVisible, panel.presence > 0, !HUDMotion.leaving(panel),
              !folded(panel), !panel.lift.away, !covered(panel), !staging(pane), panel.attachedSheet == nil,
              panel.occlusionState.contains(.visible) else { return false }
        switch pane {
        case .chat: return chat != .away
        case .page: return page != nil && peek == nil
        default: return panel.issue == nil
        }
    }

    static func row(for destination: NativeAgentNavigationDestination) -> ShellRailRow? {
        switch destination {
        case .sidebar(let item, let tab): shown(.item(item), tab: tab)
        case .ownPage(let id): .page(id)
        case .activity(let section): shown(.item(section == .memoryProposals ? .memories : .activity))
        case .savedThing(.dream): shown(.item(.dreams))
        case .savedThing(.memory): .item(.memories)
        case .thread, .chatShortcut: nil
        }
    }

    static func shown(_ row: ShellRailRow, tab: String? = nil) -> ShellRailRow? {
        guard case .item(let item) = row else { return row == .divider ? nil : row }
        guard item != .ownPage else { return nil }
        let home = SidebarItem.shellHome(for: item)
        let page = home?.parent ?? item
        if let tab = tab ?? home?.tab { ShellRailTabStore.shared.set(tab, for: page) }
        return .item(page)
    }
}
