import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `PaneLook.swift` | `PaneLook`: the agent's pane (or kept page) drawn for the agent alone, by the shared FaceView with its Send/Keep/Close strip held at its foot as the live pane holds it (on the HUD look the bar carries the title and Close, so the strip draws neither, and a live pane's face and strip take its window's insets and lever look, a kept page's the page window's), laid out whole and drawn at most 2400 points at a time from where the request begins (`from`), saying which points of how many it holds, a HUD window shorter than its face drawn as it stands, in an offscreen borderless window never ordered in, on the HUD page pane's look (its own bar, ink and glass, the glass in the solid ground its look, the pane's own over the HUD's, takes under Reduce Transparency) the plate it wears in its conversation, at the conversation's width, or the Work pane's, at its window's own width and height when it shows in the HUD (its width in the Work pane), at 2x, its view blocks drawn in their frames by the page's own view renderer and their admitted pictures loaded before it draws; never a capture of the screen; and the agent's pane, when it is out of its conversation, shown where it goes (its HUD window, placed and sized as asked, or the Work pane's Pane tab) with the room it answers with, once a new hugging pane's first drawn height has settled; the one presentation of a pane, read from the host the body says it is out to (`PaneRoom.Standing`), what the window shows and the presentation a live host has mounted, with the asking turn (in its conversation, in sight, not in sight, or in a conversation that is not the one open, resting as its line in the HUD's card, in its own HUD window, still drawing, on the Work pane's Pane tab, held there behind another pane, tab, closed Work pane or hidden window, held for another conversation, waiting for Advanced, closed by the user this turn, closed, folded to an orb, covered, or unable to draw), answered to a show, a room and a look alike; and the live pages a pane holds, read for pane.read |

@MainActor enum PaneLook {
    static let tallest: CGFloat = 2400
    static let scale: CGFloat = 2

    static func install(on router: FaceCallRouter, appModel: AppModel) {
        router.register({ call in
            switch call {
            case .drawPane(let request): return .paneDrawn(try await draw(request, appModel: appModel))
            case .framePane(let ask):
                let work = WorkPaneState.shared, hud = HUDController.shared
                if ask.host != nil, !ask.close, !ask.id.isEmpty {
                    work.meet(ask.id, in: ask.session)
                    if !hud.isOn, ask.session == appModel.activeChatSessionId, let turn = ask.turn, !turn.isEmpty,
                       !work.userClosed(turnID: turn) { work.agentShow(.pane) }
                }
                if ask.close { work.drop(ask.id, in: ask.session) }
                var room: PaneRoom
                if ask.close || ask.host != nil || ask.id.isEmpty { room = await hud.framePane(ask) } else { room = hud.room() }
                let panes = ask.panes ?? (ask.id.isEmpty ? [] : [PaneRoom.Standing(id: ask.id, host: ask.host)])
                if !ask.close, !ask.session.isEmpty, !panes.isEmpty {
                    room.presentations = panes.map { presentation(session: ask.session, pane: $0, turn: ask.turn, appModel: appModel) }
                }
                return .paneRoom(room)
            case .readPaneViews(let page): return .paneViews(await FaceSourcePages.read(page))
            default: return nil
            }
        }, disconnect: {})
    }

    private static var mounted: [String: String] = [:]
    static var column: CGFloat?

    static func mount(_ page: String, _ version: String?) {
        if let version { mounted[page] = version }
    }

    static func unmount(_ page: String, _ version: String?) {
        if let version, mounted[page] == version { mounted[page] = nil }
    }

    static func kept(_ pane: String, of page: String, appModel: AppModel) -> String? {
        guard appModel.face.slot(.page(page)).value(as: PartFaceSnapshot.self) == nil,
              case .success? = appModel.face.slot(PageFaceKey.catalog).value(as: PartFaceCatalog.self)?.claims[pane] else { return nil }
        return pane
    }

    static func presentation(session: String, pane standing: PaneRoom.Standing, turn: String?, appModel: AppModel) -> PaneRoom.Presentation {
        let pane = standing.id
        let said = { (state: String, words: String) in PaneRoom.Presentation(pane: pane, state: state, words: words) }
        let key = PageFaceKey.pane(session, pane)
        let snapshot = appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self)
        let drawn = snapshot?.version != nil && mounted[key] == snapshot?.version
        let drawing = said("drawing", "Its place is open, but the window has not drawn this presentation of it yet.")
        let hud = HUDController.shared
        if standing.host == nil {
            if let snapshot, snapshot.drawnFace == nil, let failure = snapshot.error {
                return said("undrawn", "The conversation could not draw it: " + failure.message)
            }
            guard session == appModel.activeChatSessionId else {
                return said("other_conversation", "It stands in its own conversation, which is not the one the user has open; it is there when "
                    + "the user opens that conversation.")
            }
            let life = ApplicationLifetime.shared
            if drawn, hud.isOn ? hud.inView(.chat) : life.mainInView && life.chatIsVisible == true {
                return said(PaneRoom.Presentation.visible, "In view in the Mac conversation.")
            }
            return said(PaneRoom.Presentation.inConversation, "In the conversation. I can't confirm it's in view on the Mac.")
        }
        if hud.isOn {
            guard let panel = hud.visiblePanels.first(where: { $0.pane == .own(key) }) else {
                if standing.host == .card { return said("resting", "Its line is in the card now; no window of it is open.") }
                return said("closed", "Its HUD window is not open: the user closed it, or it closed before it drew.")
            }
            if let issue = panel.issue { return said("undrawn", "Its HUD window is open but could not draw it: " + issue + ".") }
            if panel.lift.away {
                return said("folded", "The user has folded it to an orb; it goes on there and shows again when they unfold it.")
            }
            guard drawn else { return drawing }
            if !hud.inView(panel.pane) {
                return said("covered", "Its HUD window is open and has drawn it, but it is out of the user's sight: something covers it, or the display is asleep.")
            }
            return said(PaneRoom.Presentation.visible, "In view in its Mac HUD window.")
        }
        if let snapshot, snapshot.drawnFace == nil, let failure = snapshot.error {
            return said("undrawn", "The window could not draw it: " + failure.message)
        }
        let work = WorkPaneState.shared
        guard session == appModel.activeChatSessionId else {
            return said("other_conversation", "It is held for its own conversation, which is not the one the user has open; it shows on "
                + "the Work pane's Pane tab when the user opens that conversation.")
        }
        guard work.here(in: session, appModel: appModel).last == pane else {
            return said("held", "Another pane of this conversation holds the Work pane's Pane tab, so this one is not on screen.")
        }
        guard appModel.facePreference(SimpleViewMode.key, as: String.self) == SimpleViewMode.advanced else {
            return said("waiting_for_advanced", "The window is not in Advanced view, the only one that draws the Work pane, so it waits "
                + "on the Pane tab until the user switches to Advanced (or to the HUD, where it is a window of its own).")
        }
        guard work.isOpen else {
            if let turn, !turn.isEmpty, work.userClosed(turnID: turn) {
                return said("closed_by_user", "The user closed the Work pane during this turn, so it waits on the Pane tab until the user opens the Work pane.")
            }
            return said("held", "The Work pane is closed, so it waits on the Pane tab until the Work pane opens.")
        }
        guard work.tab == .pane else { return said("held", "The Work pane shows another of its tabs, so it waits on the Pane tab.") }
        guard WorkPaneState.visibleChat(appModel) else {
            return said("held", "The window or its chat is not showing, so it waits on the Work pane's Pane tab.")
        }
        return drawn ? said(PaneRoom.Presentation.visible, "In view in the Mac Work pane.") : drawing
    }

    private static func presentation(_ request: PaneDrawRequest, appModel: AppModel) -> PaneRoom.Presentation? {
        request.pane.map {
            presentation(session: request.session ?? "", pane: PaneRoom.Standing(id: $0, host: request.host), turn: request.turn, appModel: appModel)
        }
    }

    private static func inPlace(_ request: PaneDrawRequest) -> Bool { request.pane != nil && request.host == nil }

    private static func showing(_ request: PaneDrawRequest, appModel: AppModel) -> (surface: String, width: Double?, height: Double?)? {
        if let presented = presentation(request, appModel: appModel),
           ![PaneRoom.Presentation.visible, "folded", "covered"].contains(presented.state) { return nil }
        if inPlace(request) { return (PaneDrawRequest.conversation, column.map(Double.init), nil) }
        let hud = HUDController.shared
        if hud.isOn {
            let own = HUDPane.own(request.page.map { HUDController.keptPrefix + $0 } ?? PageFaceKey.pane(request.session ?? "", request.pane ?? ""))
            let paged = request.page != nil && (hud.peek ?? hud.page) == .place(.page(request.page ?? ""))
            guard let panel = hud.visiblePanels.first(where: { $0.pane == own || paged && $0.pane == .page }) else { return nil }
            let glass = NSRect(origin: .zero, size: panel.whole).insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin)
            return ("hud", Double(glass.width), Double(glass.height))
        }
        guard request.pane != nil else { return nil }
        return ("window", ApplicationLifetime.shared.chatIsVisible == true ? WorkPaneState.shared.mountedWidth : nil, nil)
    }

    static func draw(_ request: PaneDrawRequest, appModel: AppModel) async throws -> PaneDrawing {
        let shown = showing(request, appModel: appModel)
        let surface = request.surface ?? shown?.surface ?? (inPlace(request) ? PaneDrawRequest.conversation : "hud")
        let stored = appModel.facePreference(WorkPaneSnapshot.Preferences.widthKey, as: Double.self)
        let widths = PaneRoom.widths
        let chosen: (width: Double, height: Double?, from: String)
        if let asked = request.width {
            chosen = (asked, nil, "asked")
        } else if let shown, shown.surface == surface {
            guard let live = shown.width else {
                throw WireFailure(code: "pane_layout_pending", message: "The Work pane has not been measured yet. Nothing was drawn.",
                                  cause: nil, effects: .none)
            }
            chosen = (live, shown.height, widths.contains(live) ? "on_screen" : "on_screen_limited")
        } else if surface == PaneDrawRequest.conversation {
            chosen = (Double(column ?? NativeAgentShellLayout.replyMaxWidth), nil, column == nil ? "default" : "conversation")
        } else if surface == "window", let stored {
            chosen = (stored, nil, "work_pane")
        } else {
            chosen = (surface == "hud" ? 420 : 520, nil, "default")
        }
        let width = CGFloat(min(max(chosen.width, widths.lowerBound), widths.upperBound))
        let window = request.from == nil ? chosen.height.map { CGFloat(min(max($0, PaneRoom.heights.lowerBound), tallest)) } : nil
        let hud = surface == "hud"
        let stills = request.face.stills
        FaceSourceStills.shared.hold(stills)
        defer { FaceSourceStills.shared.release(stills) }
        await FaceSourceStills.shared.loaded(stills)
        try Task.checkCancellation()
        let standing = HUDController.shared.glass
        let own = request.glass ?? request.page.flatMap { HUDController.shared.keptGlass(HUDController.keptPrefix + $0) }
        let coat = HUDGlass.Coat.of(own.map { $0.over(standing) } ?? standing)
        let root = { (request: PaneDrawRequest, window: CGFloat?, part: (from: CGFloat, height: CGFloat)?) in AnyView(
            PaneLookView(request: request, hud: hud, inPlace: surface == PaneDrawRequest.conversation, fills: window != nil)
                .environment(\.hudCoat, coat)
                .frame(width: width, height: window, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .offset(y: -(part?.from ?? 0))
                .frame(width: width, height: part?.height, alignment: .top)
                .clipped()
                .environment(\.quietOffscreenRead, true)
                .environment(\.faceHoldsDocuments, false)
                .environment(\.faceDrawnOnce, true)
                .macFaceStyle()
                .transaction { $0.animation = nil }
                .environment(\.appearsActive, true)
        ) }
        let hosting = NSHostingView(rootView: root(request, nil, nil))
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 10)
        let host = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        host.appearance = hud ? NSAppearance(named: .vibrantDark) : AppearanceController.shared.appearance
        host.isReleasedWhenClosed = false
        host.contentView = hosting
        defer { host.contentView = nil; host.close() }
        let natural = { (request: PaneDrawRequest) -> CGFloat in
            hosting.rootView = root(request, nil, nil)
            hosting.layoutSubtreeIfNeeded()
            return max(hosting.fittingSize.height.rounded(.up), 1)
        }
        let whole = natural(request)
        let from = min(max(CGFloat(request.from ?? 0), 0), whole - 1)
        let to: CGFloat
        let size: CGSize
        if let window, window < whole {
            var bare = request
            bare.levers = []
            to = max(window - (whole - natural(bare)), 0)
            size = CGSize(width: width, height: window)
            hosting.rootView = root(request, window, nil)
        } else {
            to = min(whole, from + tallest)
            size = CGSize(width: width, height: window ?? (to - from))
            hosting.rootView = root(request, window, window == nil && to - from < whole ? (from: from, height: to - from) : nil)
        }
        host.setContentSize(size)
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        await Task.yield()
        try Task.checkCancellation()
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw WireFailure(code: "draw_allocation_failed", message: "The pane's bitmap could not be allocated. Nothing was drawn.", cause: nil, effects: .none)
        }
        bitmap.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw WireFailure(code: "draw_encoding_failed", message: "The pane's bitmap could not be encoded as PNG. Nothing was drawn.", cause: nil, effects: .none)
        }
        return PaneDrawing(png: png, pixelWidth: bitmap.pixelsWide, pixelHeight: bitmap.pixelsHigh, surface: surface, width: Double(width),
                           widthFrom: chosen.from, showing: shown?.surface,
                           from: Double(from), to: Double(to), whole: Double(whole), presentation: presentation(request, appModel: appModel))
    }
}

private struct PaneLookView: View {
    let request: PaneDrawRequest
    let hud: Bool
    let inPlace: Bool
    let fills: Bool
    @State private var session = FacePageSession()

    var body: some View {
        if hud {
            VStack(spacing: 0) {
                HUDPaneBar(title: request.title, closeLabel: "Close pane") {}
                drawn
                    .frame(maxHeight: fills ? .infinity : nil, alignment: .top)
                    .clipped()
            }
            .hudGlass(in: RoundedRectangle(cornerRadius: ShellRadius.pane, style: .continuous))
            .environment(\.hudPane, .own(""))
            .environment(\.layoutProfile, SimpleViewMode.simple)
            .environment(\.faceStyle, request.page == nil ? FaceStyle.hudPane : FaceStyle.hud)
            .hudWords()
            .environment(\.colorScheme, .dark)
        } else if inPlace {
            ViewPlate(title: request.title, line: FaceLineView(request.face, session: session), dragged: nil, scrolls: false) {
                EmptyView()
            } content: {
                FaceView(face: ViewPlateRoom.body(request.face), door: ReadOnlyFaceDoor(), session: session, leaf: Self.leaf)
            } foot: {
                if let send = ViewLevers(request.levers).send { Text(send.label).font(ShellType.labelSemibold) }
            }
            .background(NativeAgentShell.room)
            .environment(\.colorScheme, AppearanceController.shared.colorScheme)
        } else {
            drawn
                .background(NativeAgentShell.room)
                .environment(\.colorScheme, AppearanceController.shared.colorScheme)
        }
    }

    private static func leaf(_ block: PartFace.Block) -> AnyView {
        block.kind == "view" ? FacePageView.leaf(block) : AnyView(Text(block.alt ?? PartFace.Block.updateNote).foregroundStyle(.secondary))
    }

    private var drawn: some View {
        let face = request.face
        let levers = ConversationPaneView.strip(request.levers, barred: hud)
        let pane = hud && request.page == nil
        let inset = ConversationPaneView.inset(under: face.line, barred: pane)
        return VStack(spacing: NativeAgentSpacing.sm) {
            FaceView(face: face.bare(line: face.line),
                     door: ReadOnlyFaceDoor(), session: session, leaf: Self.leaf)
                .padding(.horizontal, inset.leading)
                .frame(maxWidth: .infinity, minHeight: fills ? 0 : nil, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
                .clipped()
            if !levers.isEmpty {
                FaceView(face: PartFace(sections: levers), door: ReadOnlyFaceDoor(), session: session, strip: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(ConversationPaneView.Strip(barred: pane, side: inset.leading))
                    .layoutPriority(1)
            }
        }
        .padding(.top, inset.top)
        .padding(.bottom, inset.bottom)
    }
}
