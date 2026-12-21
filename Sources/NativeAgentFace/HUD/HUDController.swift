// Blueprint: | `HUDController.swift` | `HUDController`: HUD mode entry (telling the body it is up, so the panes kept until closed come back, each opened quietly where the user last left it, its hand-made size kept) and exit (the Work pane turned to its Pane tab when the pane it holds for the open conversation, the one the agent showed last, showed in its own window, so the pane continues there), the panes' panels, each placed before it arrives and let go through `HUDMotion` (a leaving page or Work pane keeps drawing what it showed), chat fold, page pane with its peek and its kept frame, the Work pane beside it (Look, Make, Sense), the command palette's pane (`HUDController+Palette.swift`), the agent's pane windows (opened, placed, sized and tossed by `framePane`, which answers a show once the presentation revision it asked for has measured at the pane's own width and been hugged, or with the plain reason it cannot (`settledRoom`: replaced by a newer show, every wait of a presentation the pane's published one displaced settled once, drawn or not, unable to hug, unable to draw, closed or cancelled; what keeps it from drawing named in the room, `undrawn`), and answers every room with the HUD's glass as this window resolved it and whether Reduce Transparency draws it solid, each as tall as its drawing until a height the agent gives or the user's resize makes it exact (`hug`: its natural height, between one row and the lesser of 70% of the display and the room between its resting edge and the display's far edge, held on the visible frame, its resting edge held as it was placed or dropped, snapped while it arrives, else eased on the glide unless another kind of move is under way, a glide in flight retargeted on the stage it was given over its whole reach, its speed carried, the clicks then routed afresh), whether the user has hold of one whose presentation is leaving, the room it answers with, each pane's own glass look in it, a kept one's window, which keeps the glass look the pane had at Keep beside its frame), the HUD's glass look (the standing `nativeagent.hudGlass` preference), the peek a place shows (a link, page or tab followed once the user has acted in the peek moves the peek instead of keeping it; hovering never replaces a page whose field is being edited or that holds a destination in place), the card's and the peek's moves, resizes and closing handed to the places' hold (`HUDController+Places.swift`), and `HUDLayout` memory (an unreadable record, bytes that do not decode or a value of another type, left untouched: entry locked with the chat folded to the orb, said on the places, nothing written by the HUD or by a pane closing while it is off until a clean reopen); a pane window's drawing, touch and end speak only for the window that is that pane's now (a show of a pane whose window is leaving opens a fresh window), an end closing and forgetting the pane only while its slot is still empty; a Chat jump from the command palette hands Chat the keyboard |

import AppKit
import NativeAgentShared
import Observation
import SwiftUI

enum HUDPage: Hashable {
    case place(ShellRailRow)
    case contact(String)
    case helper(String)
}

struct HUDLayout: Codable, Equatable {
    struct Place: Codable, Equatable {
        var frame: CGRect
        var edges: [Int]
        var display: UInt32?
        var glass: GlassLook?
        var sized: Bool?

        var edgeSet: Set<NSRectEdge> { Set(edges.compactMap { NSRectEdge(rawValue: NSRectEdge.RawValue($0)) }) }
    }

    static let key = "NativeAgent.hud.layout"

    var panes: [String: Place] = [:]
    var chatFolded = false
    var locked = false

    static func load() -> HUDLayout? {
        guard let stored = UserDefaults.standard.object(forKey: key) else { return HUDLayout() }
        guard let data = stored as? Data else { return nil }
        return try? JSONDecoder().decode(HUDLayout.self, from: data)
    }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}

@MainActor
@Observable
final class HUDController {
    static let shared = HUDController()
    private static let inset: CGFloat = 16
    private static let hugCeiling: CGFloat = 0.7
    static let keptPrefix = "page/"

    private(set) var isOn = false
    private(set) var chatFolded = false
    private(set) var page: HUDPage?
    private(set) var peek: HUDPage?
    private(set) var work: WorkPaneTab?
    var placesOpen = false
    var placesKept = false
    var placesShown = false { didSet { placesReshaped() } }
    var placesUnfold: CGFloat = 0 { didSet { placesReshaped() } }
    var placesHeld: CGFloat?
    private(set) var growsUp: Set<HUDPane> = [] { didSet { placesReshaped() } }
    private(set) var layoutUnreadable = false
    private var parting: HUDPage?

    var shown: HUDPage? { peek ?? page ?? parting }

    var glass: GlassLook? { appModel?.facePreference(GlassLook.key, as: String.self).flatMap(GlassLook.init(stored:)) }

    @ObservationIgnored private weak var appModel: AppModel?
    @ObservationIgnored private(set) var panels: [HUDPane: HUDPanel] = [:]
    @ObservationIgnored private var hiddenMain: NSWindow?
    @ObservationIgnored private var panePlaces: [String: HUDLayout.Place] = [:]
    @ObservationIgnored private var lastPlaces: [ShellSurface: ShellRailRow] = [:]
    @ObservationIgnored private var frames: [HUDPane: NSRect] = [:]
    @ObservationIgnored private var asked: [String: PaneRoom.Ask] = [:]
    @ObservationIgnored private var modeChanges: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored var lastInside: (point: NSPoint, pane: HUDPane)?
    @ObservationIgnored var grace: (timer: Timer, from: NSPoint)?
    @ObservationIgnored var unfolding: HUDPresenceAnimator?
    @ObservationIgnored var placesFrame: CGRect = .zero { didSet { placesReshaped() } }
    @ObservationIgnored var placesCard: CGFloat = 0 { didSet { placesReshaped() } }
    @ObservationIgnored var placesHolds: [UUID: CGFloat] = [:]
    @ObservationIgnored private var peekActed = false

    private init() {}

    func attach(appModel: AppModel) {
        guard self.appModel == nil else { return }
        self.appModel = appModel
        let modes = Observations { [weak appModel] in appModel?.facePreference(SimpleViewMode.key, as: String.self) }
        modeChanges = Task { [weak self] in
            for await mode in modes {
                guard !Task.isCancelled, let self else { return }
                guard let mode else { continue }
                if mode == SimpleViewMode.hud { enter() } else { leave() }
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard window === ShotgunController.mainWindow() else { return }
                    HUDController.shared.mainWindowArrived(window)
                }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard let panel = window as? HUDPanel else { return }
                    panel.paneMoved()
                    HUDController.shared.contentResized(panel)
                }
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { notice in
                guard let window = notice.object as? NSWindow else { return }
                MainActor.assumeIsolated {
                    guard let panel = window as? HUDPanel else { return }
                    panel.paneMoved()
                    HUDController.shared.frames[panel.pane] = panel.frame
                    if panel.pane == .presence || panel.pane == .page { HUDController.shared.placesMoved() }
                }
            },
            center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { HUDController.shared.screensChanged() }
            },
        ] + placesObservers()
        hearPalette()
    }

    private func screensChanged() {
        guard isOn else { return }
        for panel in visiblePanels where !panel.isResizing {
            HUDMotion.stopSettling(panel)
            place(panel)
        }
        placesMoved()
        HUDTouch.shared.follow()
    }

    func mainWindowArrived(_ window: NSWindow) {
        guard isOn else { return }
        hiddenMain = window
        window.orderOut(nil)
    }

    private func enter() {
        guard !isOn, appModel != nil else { return }
        isOn = true
        let saved = HUDLayout.load()
        layoutUnreadable = saved == nil
        let layout = saved ?? HUDLayout(chatFolded: true, locked: true)
        panePlaces = layout.panes
        HUDMotion.locked = layout.locked
        chatFolded = layout.chatFolded
        HUDMotion.onSettle = { pane, frame, edges in HUDController.shared.settled(pane, frame: frame, edges: edges) }
        if let main = ShotgunController.shared.yieldHiddenMain() ?? ShotgunController.mainWindow() { mainWindowArrived(main) }
        ApplicationLifetime.shared.activateMainWindow()
        show(.presence)
        show(.views)
        show(chatFolded ? .orb : .chat)
        RendererProtection.shared.publish()
        HUDTouch.shared.open()
        if let client = appModel?.client { Task { _ = try? await client.act(.hudUp) } }
    }

    var visiblePanels: [HUDPanel] { panels.values.filter { $0.isVisible && !HUDMotion.leaving($0) } }

    private func leave() {
        guard isOn else { return }
        isOn = false
        HUDTouch.shared.close()
        HUDGhost.hide()
        if let session = appModel?.activeChatSessionId, let pane = WorkPaneState.shared.panes[session],
           visiblePanels.contains(where: { $0.pane == .own(PageFaceKey.pane(session, pane)) }) {
            WorkPaneState.shared.agentShow(.pane)
        }
        parting = shown
        for pane in Array(panels.keys) { close(pane) }
        HUDMotion.onSettle = nil
        page = nil
        peek = nil
        placesOpen = false
        placesKept = false
        lastInside = nil
        endGrace()
        unfolding?.cancel()
        unfolding = nil
        placesUnfold = 0
        placesShown = false
        placesHeld = nil
        placesHolds = [:]
        peekActed = false
        let main = hiddenMain ?? ShotgunController.mainWindow()
        hiddenMain = nil
        if let main {
            main.alphaValue = 1
            let fitted = WindowFrame.onScreen(main.frame, screens: Self.screens)
            if fitted != main.frame { main.setFrame(fitted, display: false) }
            NSApp.activate()
            main.makeKeyAndOrderFront(nil)
        } else {
            ApplicationLifetime.shared.activateMainWindow()
        }
        RendererProtection.shared.publish()
    }

    func showChat(focus: Bool = false) {
        guard isOn else { return }
        if chatFolded { return unfold(focus: focus) }
        if panels[.chat] == nil { show(.chat) }
        panels[.chat]?.orderFrontRegardless()
        HUDTouch.shared.follow()
        if focus { panels[.chat]?.makeKey() }
    }

    func fold() {
        guard isOn, !chatFolded else { return }
        if let chat = panels[.chat] {
            RendererProtection.shared.release(chat)
            chat.finishResize()
            record(.chat, frame: chat.frame, edges: chat.snappedEdges)
            HUDMotion.depart(chat) {
                chat.orderOut(nil)
                RendererProtection.shared.publish()
            }
        }
        chatFolded = true
        saveLayout()
        show(.orb)
        RendererProtection.shared.publish()
    }

    func unfold(focus: Bool = false) {
        guard isOn, chatFolded else { return }
        chatFolded = false
        saveLayout()
        close(.orb)
        show(.chat)
        if focus { panels[.chat]?.makeKey() }
        RendererProtection.shared.publish()
    }

    func toggleLock() {
        HUDMotion.locked.toggle()
        if HUDMotion.locked {
            for panel in Array(panels.values) { panel.finishResize() }
        }
        saveLayout()
    }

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
        if case .place(.page(let id)) = next, panePlaces[Self.keptPrefix + id] != nil {
            show(.own(Self.keptPrefix + id))
            if placesKept { closePlaces() }
            return RendererProtection.shared.publish()
        }
        if case .place(let row) = next, let surface = row.surface { lastPlaces[surface] = row }
        if placesOpen, !placesKept, case .place = next, next != page {
            peek = next
            peekActed = true
            presentPage()
            return RendererProtection.shared.publish()
        }
        page = next
        peek = nil
        presentPage()
        if case .place = next, placesKept { closePlaces() }
        RendererProtection.shared.publish()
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
        guard isOn, placesOpen, !editingPage, !staging(.page) else { return }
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

    private func movesPeek(to row: ShellRailRow) -> Bool {
        guard peek != nil, placesOpen, row != .item(.chat) else { return false }
        if case .page(let id) = row, panePlaces[Self.keptPrefix + id] != nil { return false }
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

    private func presentPage() {
        parting = nil
        show(.page)
    }

    func open(_ destination: NativeAgentNavigationDestination) -> Bool {
        guard let row = Self.row(for: destination) else { return false }
        if peekActed, movesPeek(to: row) { return true }
        open(.place(row))
        return true
    }

    func follow(_ destination: NativeAgentNavigationDestination) {
        if case .ownPage(let id) = destination, panePlaces[Self.keptPrefix + id] != nil {
            show(.own(Self.keptPrefix + id))
            return RendererProtection.shared.publish()
        }
        guard page != nil, panels[.page]?.isVisible == true, let row = Self.row(for: destination), row != .item(.chat) else { return }
        if let surface = row.surface { lastPlaces[surface] = row }
        page = .place(row)
    }

    private static func row(for destination: NativeAgentNavigationDestination) -> ShellRailRow? {
        switch destination {
        case .sidebar(let item, let tab): shown(.item(item), tab: tab)
        case .ownPage(let id): .page(id)
        case .activity(let section): shown(.item(section == .memoryProposals ? .memories : .activity))
        case .savedThing(.botReply): .item(.chat)
        case .savedThing(.dream): shown(.item(.dreams))
        case .savedThing(.memory): .item(.memories)
        case .chatShortcut: nil
        }
    }

    private static func shown(_ row: ShellRailRow, tab: String? = nil) -> ShellRailRow? {
        guard case .item(let item) = row else { return row == .divider ? nil : row }
        guard item != .ownPage else { return nil }
        let home = SidebarItem.shellHome(for: item)
        let page = home?.parent ?? item
        if let tab = tab ?? home?.tab { ShellRailTabStore.shared.set(tab, for: page) }
        return .item(page)
    }

    func show(_ pane: HUDPane) {
        guard isOn, let appModel else { return }
        let panel = panels[pane] ?? make(pane, appModel: appModel)
        if !panel.isVisible { place(panel) }
        present(panel)
    }

    private func present(_ panel: HUDPanel, yielding: Bool = false) {
        HUDMotion.arrive(panel)
        if yielding { HUDTouch.shared.yield(panel) }
        HUDTouch.shared.follow()
    }

    private func make(_ pane: HUDPane, appModel: AppModel) -> HUDPanel {
        let content: AnyView = switch pane {
        case .presence: AnyView(HUDPresencePane())
        case .views: AnyView(HUDViewsPane())
        case .chat: AnyView(HUDChatPane())
        case .orb: AnyView(HUDOrbPane())
        case .palette: AnyView(HUDPalettePane())
        case .page: AnyView(HUDPagePane())
        case .work: AnyView(HUDWorkPane())
        case .own(let key): AnyView(HUDOwnPane(key: key))
        }
        let size: NSSize? = switch pane {
        case .page: pageSize()
        case .own(let key): ownSize(key)
        case .work: ownSize(HUDPane.work.key)
        default: nil
        }
        let panel = HUDPanel(pane: pane, content: content.environment(appModel).macFaceStyle(), size: size)
        panels[pane] = panel
        return panel
    }

    func close(_ pane: HUDPane) {
        guard let panel = panels[pane] else { return }
        RendererProtection.shared.release(panel)
        panel.drew(why: "its window closed before its height settled")
        panel.finishResize()
        frames[pane] = nil
        if pane == .page || pane == .presence { placesMoved() }
        HUDMotion.depart(panel) {
            let hud = HUDController.shared
            if hud.panels[pane] === panel {
                hud.panels[pane] = nil
                hud.parted(pane)
            }
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
            RendererProtection.shared.publish()
        }
        HUDTouch.shared.follow()
    }

    private func parted(_ pane: HUDPane) {
        switch pane {
        case .page: parting = nil
        case .work: work = nil
        default: break
        }
    }

    private func place(_ panel: HUDPanel) {
        let pane = panel.pane
        let size = panel.frame.size
        let frame: NSRect = switch pane {
        case .page: (peek == nil ? restored(pane, size: size) : nil) ?? besidePresence(size)
        case .own, .work: restored(pane, size: size) ?? clear(besidePresence(size), of: panel)
        case .orb: orbFrame(size)
        case .palette: paletteFrame(size)
        default: restored(pane, size: size) ?? defaultFrame(pane, size: size)
        }
        frames[pane] = frame
        panel.setFrame(frame, display: true)
        panel.snappedEdges = Self.edges(of: frame)
        panel.rest(on: panel.snappedEdges)
    }

    private static func edges(of frame: NSRect) -> Set<NSRectEdge> {
        screen(containing: frame).map { HUDMotion.flushEdges(frame, in: $0.visibleFrame) } ?? []
    }

    private func restored(_ pane: HUDPane, size: NSSize) -> NSRect? {
        guard let place = panePlaces[pane.key] else { return nil }
        let edges = place.edgeSet
        var frame = place.frame
        let screen = NSScreen.screens.first { $0.displayID != nil && $0.displayID == place.display }
        if screen == nil { frame = WindowFrame.onScreen(frame, screens: Self.screens) }
        guard let visible = (screen ?? Self.screen(containing: frame))?.visibleFrame else { return frame }
        if !HUDPanel.resizable(pane) {
            let up = growth(pane, frame: frame, edges: edges, in: visible)
            frame = NSRect(x: edges.contains(.maxX) ? frame.maxX - size.width : frame.minX,
                           y: up ? frame.minY : frame.maxY - size.height,
                           width: size.width, height: size.height)
        }
        if edges.contains(.minX) { frame.origin.x = visible.minX } else if edges.contains(.maxX) { frame.origin.x = visible.maxX - frame.width }
        if edges.contains(.maxY) { frame.origin.y = visible.maxY - frame.height } else if edges.contains(.minY) { frame.origin.y = visible.minY }
        return HUDPanel.resizable(pane) ? Self.fit(frame, in: visible) : DetachedChatFramePlacement.clamp(frame, within: visible)
    }

    private func defaultFrame(_ pane: HUDPane, size: NSSize) -> NSRect {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let inset = Self.inset, margin = HUDPanel.margin
        switch pane {
        case .presence:
            return NSRect(x: visible.minX + inset - margin, y: visible.maxY - 170 + margin - size.height, width: size.width, height: size.height)
        case .views:
            return NSRect(x: visible.maxX - inset + margin - size.width, y: visible.maxY - inset + margin - size.height,
                          width: size.width, height: size.height)
        case .chat:
            let width = HUDPanel.chatGlass.width + 2 * margin
            let height = min(HUDPanel.chatGlass.height, max(HUDPanel.minSize(.chat).height, visible.height - 64 - inset)) + 2 * margin
            return Self.fit(NSRect(x: visible.maxX - inset + margin - width, y: visible.minY + inset - margin, width: width, height: height),
                            in: visible)
        case .page, .own, .work: return besidePresence(size)
        case .orb: return orbFrame(size)
        case .palette: return paletteFrame(size)
        }
    }

    private func besidePresence(_ size: NSSize) -> NSRect {
        guard let presence = panels[.presence]?.frame, let visible = Self.screen(containing: presence)?.visibleFrame else {
            let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
            return NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        }
        let margin = HUDPanel.margin
        let x = presence.midX < visible.midX ? presence.maxX - margin : presence.minX + margin - size.width
        return DetachedChatFramePlacement.clamp(NSRect(x: x, y: presence.maxY - size.height, width: size.width, height: size.height),
                                                within: visible)
    }

    private func pageVisible() -> NSRect {
        let open = panels[.page].flatMap { Self.screen(containing: $0.paneFrame) }
        return (open ?? panels[.presence].flatMap { Self.screen(containing: $0.frame) } ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func pageSize() -> NSSize {
        let visible = pageVisible()
        let margin = 2 * HUDPanel.margin
        let size = panePlaces[HUDPane.page.key]?.frame.size
            ?? NSSize(width: min(620, visible.width - 2 * Self.inset) + margin, height: min(720, visible.height - 2 * Self.inset) + margin)
        let least = HUDPanel.minSize(.page)
        return NSSize(width: min(max(size.width, least.width + margin), visible.width),
                      height: min(max(size.height, least.height + margin), visible.height))
    }

    func framePane(_ ask: PaneRoom.Ask) async -> PaneRoom {
        let key = PageFaceKey.pane(ask.session, ask.id)
        if ask.close {
            let prefix = PageFaceKey.panes + (ask.session.isEmpty ? "" : ask.session + "/")
            let tossed = { (held: String) in ask.id.isEmpty ? held.hasPrefix(prefix) : held == key }
            for pane in Array(panels.keys) {
                if case .own(let held) = pane, tossed(held) { close(pane) }
            }
            forget(tossed)
            asked = asked.filter { !tossed($0.key) }
            RendererProtection.shared.publish()
            return room()
        }
        guard isOn, !ask.id.isEmpty, let appModel else { return room() }
        let pane = HUDPane.own(key)
        if let ended = panels[pane], ended.isVisible, !HUDMotion.leaving(ended),
           appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self) == nil {
            close(pane)
            forget { $0 == key }
            asked[key] = nil
        }
        if let leaving = panels[pane], HUDMotion.leaving(leaving) { panels[pane] = nil }
        let panel = panels[pane] ?? make(pane, appModel: appModel)
        if ask.quiet == true, panel.isVisible { return room() }
        var ask = ask
        var last = asked[key] ?? ask
        if panel.isVisible, let before = asked[key] {
            if ask.place == before.place, ask.x == before.x, ask.y == before.y { (ask.place, ask.x, ask.y) = (nil, nil, nil) }
            if ask.width == before.width, ask.height == before.height { (ask.width, ask.height) = (nil, nil) }
        }
        if ask.place != nil || ask.x != nil || ask.y != nil { (last.place, last.x, last.y) = (ask.place, ask.x, ask.y) }
        if ask.width != nil || ask.height != nil { (last.width, last.height) = (ask.width, ask.height) }
        asked[key] = last
        guard !panel.isVisible else {
            present(panel)
            guard ask.moves, !panel.isResizing, !panel.lift.armed else { return await settledRoom(panel, ask.revision) }
            let target = framed(HUDMotion.destination(panel) ?? panel.frame, ask)
            let edges = Self.edges(of: target)
            if ask.height != nil { panel.sized = true }
            panel.rest(on: edges)
            record(pane, frame: target, edges: edges)
            saveLayout()
            HUDMotion.settle(panel, to: target, edges: edges, curve: .glide, stage: Self.reach(target, panel: panel)?.union(panel.paneFrame))
            return await settledRoom(panel, ask.revision)
        }
        let saved = panePlaces[pane.key]
        place(panel)
        if let saved { panel.sized = saved.sized == true }
        if ask.moves, saved == nil || ask.quiet != true {
            var target = framed(panel.frame, ask)
            if saved == nil, ask.place == nil, ask.x == nil, ask.y == nil { target = clear(target, of: panel) }
            let edges = Self.edges(of: target)
            if ask.height != nil { panel.sized = true }
            record(pane, frame: target, edges: edges)
            saveLayout()
            panel.setFrame(target, display: false)
            panel.snappedEdges = edges
            panel.rest(on: edges)
            frames[pane] = target
        }
        if ask.quiet == true {
            HUDMotion.arrive(panel, quietly: true)
            HUDTouch.shared.follow()
        } else {
            present(panel, yielding: true)
        }
        RendererProtection.shared.publish()
        return await settledRoom(panel, ask.revision)
    }

    private func settledRoom(_ panel: HUDPanel, _ revision: String?) async -> PaneRoom {
        guard let revision else { return room() }
        let why = await panel.drawn(revision) { hug(panel) }
        var answer = room()
        answer.unsettled = why
        return answer
    }

    private func ownPanel(_ key: String, from feel: HUDGlassFeel?) -> HUDPanel? {
        panels[.own(key)].flatMap { $0.feel === feel ? $0 : nil }
    }

    func presented(_ key: String, _ version: String?, from feel: HUDGlassFeel?) {
        ownPanel(key, from: feel)?.present(version)
    }

    func hug(_ key: String, _ drawing: HUDPanel.Drawing, from feel: HUDGlassFeel?) {
        guard let panel = ownPanel(key, from: feel) else { return }
        panel.drawing = drawing
        panel.issue = nil
        hug(panel)
    }

    private func unhuggable(_ panel: HUDPanel) -> String? {
        if !isOn { return "the HUD is off" }
        if !panel.isVisible { return "its window is not shown" }
        if panel.sized { return "its height is fixed, given on a show or set by the user's hand, so it does not follow its drawing" }
        if HUDMotion.leaving(panel) { return "it is leaving" }
        if panel.isResizing || panel.lift.armed { return "the user's hand has it" }
        return nil
    }

    private static func reach(_ start: NSRect, panel: HUDPanel) -> NSRect? {
        guard let visible = screen(containing: start)?.visibleFrame else { return nil }
        let margin = 2 * HUDPanel.margin
        let room = panel.low ? visible.maxY - start.minY : start.maxY - visible.minY
        let height = max(HUDPanel.minSize(panel.pane).height + margin, min(visible.height * hugCeiling + margin, room))
        return fit(NSRect(x: start.minX, y: panel.low ? start.minY : start.maxY - height, width: start.width, height: height), in: visible)
    }

    private func hug(_ panel: HUDPanel) {
        if let why = unhuggable(panel) { return panel.drew(why: why) }
        guard let drawing = panel.drawing, panel.presence < 1 || HUDMotion.destination(panel) == nil || HUDMotion.gliding(panel) else { return }
        let start = HUDMotion.destination(panel) ?? panel.paneFrame
        guard let visible = Self.screen(containing: start)?.visibleFrame, let reach = Self.reach(start, panel: panel) else {
            return panel.drew(why: "its window is on no display")
        }
        let height = max(HUDPanel.minSize(panel.pane).height + 2 * HUDPanel.margin, min(drawing.glass + 2 * HUDPanel.margin, reach.height))
        guard abs(height - start.height) >= 1 else {
            if abs(drawing.width - (start.width - 2 * HUDPanel.margin)) < 1 { panel.drew(drawing.revision) }
            return
        }
        let target = Self.fit(NSRect(x: start.minX, y: panel.low ? start.minY : start.maxY - height, width: start.width, height: height),
                              in: visible)
        let edges = Self.edges(of: target)
        guard panel.presence < 1 else { return HUDMotion.settle(panel, to: target, edges: edges, curve: .glide, stage: reach.union(start)) }
        HUDMotion.stopSettling(panel)
        panel.setFrame(target, display: true)
        panel.snappedEdges = edges
        settled(panel.pane, frame: target, edges: edges)
    }

    func hold(_ key: String, from feel: HUDGlassFeel?) {
        ownPanel(key, from: feel)?.handled = true
    }

    func letsGo(_ key: String, from feel: HUDGlassFeel?) -> Bool {
        guard isOn, let panel = ownPanel(key, from: feel), panel.isVisible, !HUDMotion.leaving(panel) else { return false }
        return !(panel.handled || panel.isResizing || panel.lift.armed || panel.isKeyWindow
            || HUDTouch.shared.owner === panel)
    }

    func undrawn(_ key: String, why: String, from feel: HUDGlassFeel?) {
        guard let panel = ownPanel(key, from: feel) else { return }
        panel.issue = why
        panel.drew(why: "it cannot draw: " + why)
    }

    func keptGlass(_ key: String) -> GlassLook? {
        let places = isOn ? panePlaces : HUDLayout.load()?.panes ?? [:]
        return places[key]?.glass
    }

    func paneEnded(_ key: String, kept: String?, glass: GlassLook?, from feel: HUDGlassFeel?) {
        let pane = HUDPane.own(key)
        let ending = ownPanel(key, from: feel)
        let frame = ending.map { HUDMotion.destination($0) ?? $0.paneFrame }
        if ending != nil, appModel?.face.slot(.page(key)).value(as: PartFaceSnapshot.self) == nil {
            close(pane)
            forget { $0 == key }
            asked[key] = nil
        }
        if let kept, let frame {
            let keeper = HUDPane.own(Self.keptPrefix + kept)
            record(keeper, frame: frame, edges: Self.edges(of: frame), glass: glass)
            saveLayout()
            show(keeper)
        }
        RendererProtection.shared.publish()
    }

    func hidePane(_ key: String) {
        close(.own(key))
        RendererProtection.shared.publish()
    }

    private func forget(_ tossed: (String) -> Bool) {
        if isOn {
            panePlaces = panePlaces.filter { !tossed($0.key) }
            return saveLayout()
        }
        guard var layout = HUDLayout.load() else { return }
        layout.panes = layout.panes.filter { !tossed($0.key) }
        layout.save()
    }

    private func ownSize(_ key: String) -> NSSize {
        let visible = pageVisible()
        let margin = 2 * HUDPanel.margin
        let size = panePlaces[key]?.frame.size ?? NSSize(width: 420 + margin, height: 520 + margin)
        return NSSize(width: min(size.width, visible.width), height: min(size.height, visible.height))
    }

    private func clear(_ start: NSRect, of panel: HUDPanel) -> NSRect {
        let visible = Self.screen(containing: start)?.visibleFrame ?? start
        let others = visiblePanels.filter { $0 !== panel }
        let spots = others.map { HUDMotion.destination($0) ?? $0.paneFrame }
        let taken = spots.map { $0.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin) } + [Self.pointerSpot]
        if let free = Self.free(start, in: visible, avoiding: taken + (Self.frontWindows()?.frames ?? []))
            ?? Self.free(start, in: visible, avoiding: taken) { return free }
        let corners = spots.map { NSPoint(x: $0.minX, y: $0.maxY) }
        var frame = start
        for _ in corners.indices where corners.contains(where: { abs($0.x - frame.minX) < 8 && abs($0.y - frame.maxY) < 8 }) {
            frame = DetachedChatFramePlacement.clamp(frame.offsetBy(dx: 32, dy: -32), within: visible)
        }
        return frame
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
        if let place = ask.place, let visible = Self.screen(containing: start)?.visibleFrame {
            let words = Set(place.split(separator: "_").map(String.init))
            frame.origin.x = words.contains("left") ? visible.minX
                : words.contains("right") ? visible.maxX - frame.width : visible.midX - frame.width / 2
            frame.origin.y = words.contains("bottom") ? visible.minY
                : words.contains("top") ? visible.maxY - frame.height : visible.midY - frame.height / 2
        }
        if let x = ask.x { frame.origin.x = CGFloat(x) - margin }
        if let y = ask.y { frame.origin.y = Self.primaryTop - CGFloat(y) + margin - frame.height }
        guard let visible = Self.screen(containing: frame)?.visibleFrame else { return frame }
        return Self.fit(frame, in: visible)
    }

    func room() -> PaneRoom {
        var hud: [PaneRoom.Spot] = [], mine: [PaneRoom.Spot] = []
        for panel in visiblePanels {
            let frame = HUDMotion.destination(panel) ?? panel.paneFrame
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
                        front: Self.front(), glass: glass, solid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }

    private static func front() -> [PaneRoom.Spot]? {
        frontWindows().map { front in front.frames.map { spot(front.app, $0, glass: false) } }
    }

    static var primaryTop: CGFloat { NSScreen.screens.first?.frame.maxY ?? 0 }

    private static func spot(_ name: String, _ frame: NSRect, glass: Bool = true, conversation: String? = nil,
                             look: GlassLook? = nil, issue: String? = nil) -> PaneRoom.Spot {
        let rect = glass ? frame.insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin) : frame
        return PaneRoom.Spot(name: name, x: Double(rect.minX), y: Double(primaryTop - rect.maxY), width: Double(rect.width),
                             height: Double(rect.height), display: screen(containing: frame)?.localizedName ?? "", onScreen: true,
                             conversation: conversation, glass: look, issue: issue)
    }

    private func orbFrame(_ size: NSSize) -> NSRect {
        let chat = panels[.chat]?.frame ?? restored(.chat, size: .zero) ?? defaultFrame(.chat, size: .zero)
        return NSRect(x: chat.maxX - size.width, y: chat.minY, width: size.width, height: size.height)
    }

    private func settled(_ pane: HUDPane, frame: NSRect, edges: Set<NSRectEdge>) {
        frames[pane] = frame
        guard let visible = Self.screen(containing: frame)?.visibleFrame else { return }
        if pane != .chat { _ = growth(pane, frame: frame, edges: edges, in: visible) }
        switch pane {
        case .orb:
            guard var chat = panels[.chat]?.frame ?? restored(.chat, size: .zero) else { return }
            chat.origin = NSPoint(x: frame.maxX - chat.width, y: frame.minY)
            record(.chat, frame: chat, edges: HUDMotion.flushEdges(chat, in: visible))
        default:
            record(pane, frame: frame, edges: edges)
        }
        saveLayout()
        if case .own = pane, let panel = panels[pane] {
            hug(panel)
            HUDTouch.shared.follow()
        }
    }

    private func saveLayout() {
        guard !layoutUnreadable else { return }
        HUDLayout(panes: panePlaces, chatFolded: chatFolded, locked: HUDMotion.locked).save()
    }

    private func record(_ pane: HUDPane, frame: NSRect, edges: Set<NSRectEdge>, glass: GlassLook?? = nil) {
        panePlaces[pane.key] = .init(frame: frame, edges: edges.map { Int($0.rawValue) }.sorted(),
                                        display: Self.screen(containing: frame)?.displayID, glass: glass ?? panePlaces[pane.key]?.glass,
                                        sized: panels[pane]?.sized == true ? true : nil)
    }

    @discardableResult
    private func growth(_ pane: HUDPane, frame: NSRect, edges: Set<NSRectEdge>, in visible: NSRect) -> Bool {
        let up: Bool
        if edges.contains(.minY) { up = true }
        else if edges.contains(.maxY) { up = false }
        else if growsUp.contains(pane) { up = frame.minY < visible.midY }
        else { up = frame.maxY < visible.midY }
        if up != growsUp.contains(pane) {
            if up { growsUp.insert(pane) } else { growsUp.remove(pane) }
        }
        return up
    }

    private func contentResized(_ panel: HUDPanel) {
        let now = panel.frame
        let pane = panel.pane
        if pane == .presence || pane == .page { placesMoved() }
        guard isOn, !HUDPanel.resizable(pane), let old = frames[pane], old.size != now.size,
              let visible = Self.screen(containing: old)?.visibleFrame else {
            frames[pane] = now
            return
        }
        let x = panel.snappedEdges.contains(.maxX) ? old.maxX - now.width : old.minX
        let y = growsUp.contains(pane) ? old.minY : old.maxY - now.height
        let frame = DetachedChatFramePlacement.clamp(NSRect(x: x, y: y, width: now.width, height: now.height), within: visible)
        frames[pane] = frame
        if frame != now { panel.setFrame(frame, display: true) }
    }

    private static var screens: [(frame: NSRect, visible: NSRect)] {
        NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
    }

    private static func screen(containing frame: NSRect) -> NSScreen? {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let shared = frame.intersection(screen.frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) }.flatMap { overlap($0) > 0 ? $0 : nil } ?? NSScreen.main
    }

    private static func fit(_ frame: NSRect, in visible: NSRect) -> NSRect {
        var fitted = frame
        fitted.size.width = min(fitted.width, visible.width)
        fitted.size.height = min(fitted.height, visible.height)
        return DetachedChatFramePlacement.clamp(fitted, within: visible)
    }
}
