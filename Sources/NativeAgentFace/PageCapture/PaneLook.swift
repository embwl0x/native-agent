import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `PaneLook.swift` | `PaneLook`: the agent's pane (or kept page) drawn for the agent alone, by the shared FaceView with its Send/Keep/Close strip held at its foot as the live pane holds it (on the HUD look the bar carries the title and Close, so the strip draws neither, and a live pane's face and strip take its window's insets and lever look, a kept page's the page window's), a drawing taller than the cap keeping the strip whole and cutting the face above it, in an offscreen borderless window never ordered in, on the HUD page pane's look (its own bar, ink and glass, the glass in the solid ground its look, the pane's own over the HUD's, takes under Reduce Transparency) or the Work pane's, at its window's own width and height when it shows in the HUD (its width in the Work pane), at 2x, its view blocks drawn in their frames by the page's own view renderer and their admitted pictures loaded before it draws; never a capture of the screen; and the agent's pane shown where it goes (its HUD window, placed and sized as asked, or the Work pane's Pane tab) with the room it answers with, once a new hugging pane's first drawn height has settled; the one presentation of a pane, read from what the window shows and the presentation a live host has mounted, with the asking turn (in its own HUD window, still drawing, on the Work pane's Pane tab, held there behind another pane, tab, closed Work pane or hidden window, held for another conversation, waiting for Advanced, closed by the user this turn, closed, or unable to draw), answered to a show, a room and a look alike; and the live pages a pane holds, read for pane.read |

@MainActor enum PaneLook {
    static let tallest: CGFloat = 2400
    static let scale: CGFloat = 2

    static func install(on router: FaceCallRouter, appModel: AppModel) {
        router.register({ call in
            switch call {
            case .drawPane(let request): return .paneDrawn(try await draw(request, appModel: appModel))
            case .framePane(let ask):
                let work = WorkPaneState.shared
                if !ask.close, !ask.id.isEmpty {
                    work.panes[ask.session] = ask.id
                    if !HUDController.shared.isOn, ask.session == appModel.activeChatSessionId, let turn = ask.turn, !turn.isEmpty,
                       !work.userClosed(turnID: turn) { work.agentShow(.pane) }
                }
                var room = await HUDController.shared.framePane(ask)
                let panes = ask.panes ?? (ask.id.isEmpty ? [] : [ask.id])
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

    static func mount(_ page: String, _ version: String?) {
        if let version { mounted[page] = version }
    }

    static func unmount(_ page: String, _ version: String?) {
        if let version, mounted[page] == version { mounted[page] = nil }
    }

    static func presentation(session: String, pane: String, turn: String?, appModel: AppModel) -> PaneRoom.Presentation {
        let said = { (state: String, words: String) in PaneRoom.Presentation(pane: pane, state: state, words: words) }
        let key = PageFaceKey.pane(session, pane)
        let snapshot = appModel.face.slot(.page(key)).value(as: PartFaceSnapshot.self)
        let drawn = snapshot?.version != nil && mounted[key] == snapshot?.version
        let drawing = said("drawing", "Its place is open, but the window has not drawn this presentation of it yet.")
        let hud = HUDController.shared
        if hud.isOn {
            guard let panel = hud.visiblePanels.first(where: { $0.pane == .own(key) }) else {
                return said("closed", "Its HUD window is not open: the user closed it, or it closed before it drew.")
            }
            if let issue = panel.issue { return said("undrawn", "Its HUD window is open but could not draw it: " + issue + ".") }
            return drawn ? said(PaneRoom.Presentation.visible, "The user sees it now, in its own HUD window.") : drawing
        }
        if let snapshot, snapshot.drawnFace == nil, let failure = snapshot.error {
            return said("undrawn", "The window could not draw it: " + failure.message)
        }
        let work = WorkPaneState.shared
        guard session == appModel.activeChatSessionId else {
            return said("other_conversation", "It is held for its own conversation, which is not the one the user has open; it shows on "
                + "the Work pane's Pane tab when the user opens that conversation.")
        }
        guard work.panes[session] == pane else {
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
        guard ShotgunController.mainWindow()?.isVisible == true, ApplicationLifetime.shared.chatIsVisible != false else {
            return said("held", "The window or its chat is not showing, so it waits on the Work pane's Pane tab.")
        }
        return drawn ? said(PaneRoom.Presentation.visible, "The user sees it now, on the Work pane's Pane tab.") : drawing
    }

    private static func showing(_ request: PaneDrawRequest, appModel: AppModel) -> (surface: String, width: Double?, height: Double?)? {
        if let pane = request.pane,
           presentation(session: request.session ?? "", pane: pane, turn: request.turn, appModel: appModel).state != PaneRoom.Presentation.visible {
            return nil
        }
        let hud = HUDController.shared
        if hud.isOn {
            let own = HUDPane.own(request.page.map { HUDController.keptPrefix + $0 } ?? PageFaceKey.pane(request.session ?? "", request.pane ?? ""))
            let paged = request.page != nil && (hud.peek ?? hud.page) == .place(.page(request.page ?? ""))
            guard let panel = hud.visiblePanels.first(where: { $0.pane == own || paged && $0.pane == .page }) else { return nil }
            let glass = (HUDMotion.destination(panel) ?? panel.paneFrame).insetBy(dx: HUDPanel.margin, dy: HUDPanel.margin)
            return ("hud", Double(glass.width), Double(glass.height))
        }
        guard request.pane != nil else { return nil }
        return ("window", ApplicationLifetime.shared.chatIsVisible == true ? WorkPaneState.shared.mountedWidth : nil, nil)
    }

    static func draw(_ request: PaneDrawRequest, appModel: AppModel) async throws -> PaneDrawing {
        let shown = showing(request, appModel: appModel)
        let surface = request.surface ?? shown?.surface ?? "hud"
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
        } else if surface == "window", let stored {
            chosen = (stored, nil, "work_pane")
        } else {
            chosen = (surface == "hud" ? 420 : 520, nil, "default")
        }
        let width = CGFloat(min(max(chosen.width, widths.lowerBound), widths.upperBound))
        let height = chosen.height.map { CGFloat(min(max($0, PaneRoom.heights.lowerBound), tallest)) }
        let hud = surface == "hud"
        let stills = request.face.stills
        FaceSourceStills.shared.hold(stills)
        defer { FaceSourceStills.shared.release(stills) }
        await FaceSourceStills.shared.loaded(stills)
        try Task.checkCancellation()
        let standing = HUDController.shared.glass
        let own = request.glass ?? request.page.flatMap { HUDController.shared.keptGlass(HUDController.keptPrefix + $0) }
        let coat = HUDGlass.Coat.of(own.map { $0.over(standing) } ?? standing)
        let root = { (height: CGFloat?) in AnyView(
            PaneLookView(request: request, hud: hud, fills: height != nil)
                .environment(\.hudCoat, coat)
                .frame(width: width, height: height, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.quietOffscreenRead, true)
                .environment(\.faceHoldsDocuments, false)
                .environment(\.faceDrawnOnce, true)
                .macFaceStyle()
                .transaction { $0.animation = nil }
                .environment(\.appearsActive, true)
        ) }
        let hosting = NSHostingView(rootView: root(height))
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 10)
        let host = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        host.appearance = hud ? NSAppearance(named: .vibrantDark) : AppearanceController.shared.appearance
        host.isReleasedWhenClosed = false
        host.contentView = hosting
        defer { host.contentView = nil; host.close() }
        hosting.layoutSubtreeIfNeeded()
        let tall = hosting.fittingSize.height
        if height == nil, tall > tallest { hosting.rootView = root(tallest) }
        let size = CGSize(width: width, height: min(max(tall.rounded(.up), 1), tallest))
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
                           widthFrom: chosen.from, showing: shown?.surface, cut: tall > tallest,
                           presentation: request.pane.map { presentation(session: request.session ?? "", pane: $0, turn: request.turn, appModel: appModel) })
    }
}

private struct PaneLookView: View {
    let request: PaneDrawRequest
    let hud: Bool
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
            .environment(\.layoutProfile, SimpleViewMode.simple)
            .environment(\.faceStyle, request.page == nil ? FaceStyle.hudPane : FaceStyle.hud)
            .hudWords()
            .environment(\.colorScheme, .dark)
        } else {
            drawn
                .background(NativeAgentShell.room)
                .environment(\.colorScheme, AppearanceController.shared.colorScheme)
        }
    }

    private var drawn: some View {
        let face = request.face
        let levers = ConversationPaneView.strip(request.levers, barred: hud)
        let pane = hud && request.page == nil
        let inset = ConversationPaneView.inset(under: face.line, barred: pane)
        return VStack(spacing: NativeAgentSpacing.sm) {
            FaceView(face: PartFace(line: face.line, sections: face.sections, detail: face.detail, columns: face.columns),
                     door: ReadOnlyFaceDoor(), session: session, leaf: { block in
                         block.kind == "view" ? FacePageView.leaf(block)
                             : AnyView(Text(block.alt ?? PartFace.Block.updateNote).foregroundStyle(.secondary))
                     })
                .padding(.horizontal, inset.leading)
                .frame(maxWidth: .infinity, minHeight: fills ? 0 : nil, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
                .clipped()
            if !levers.isEmpty {
                FaceView(face: PartFace(sections: levers), door: ReadOnlyFaceDoor(), session: session, filters: false)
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
