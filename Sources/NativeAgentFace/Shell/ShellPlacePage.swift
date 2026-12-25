import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellPlacePage.swift` | `ShellPlacePage`, the one host every shell draws a place's page in (Advanced, Simple, each HUD pane): its notice, its tabs (a HUD pane's bar draws them there instead), its ask bar standing over the page's foot, the page dissolving as it reaches it and passing beneath (`ShellPageSpace`, which also says from the space the page is given, under 700 by 560 points, that what a page says about itself scrolls with it, `pageHeadScrolls`), and the last four pages it has shown, most recent first, kept mounted in its room so coming back to one is a change of opacity; only the shown one is visible, hit-testable and exposed to accessibility, each holding the one stage that says whether it is shown (`facePageStage`, set once, so a switch changes no environment value and no enabled state over a page) and a hidden one hidden as Chat is, the focus it held let go when it is left; Chat shows none and keeps them, and the last place's tabs and ask bar stay laid out and hidden under it, so the room keeps its size and a kept page is not measured again by coming back; a hidden page is held at the size it last showed at (`ShellHeld`), so sizing the window lays out the shown page alone; the page the pointer reaches for (`ShellReach`) is mounted hidden beside them with its stage `reached`, so it reads while the pointer stays and the click is a change of opacity even on a first visit, and it joins the four only when shown; the pages laid ahead (`ShellReach.laid`) stay mounted the same way, their stage left, until memory is asked for back; an offscreen drawing draws only the shown page |

struct ShellPlacePage: View {
    private static let keptPages = 4
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.shellReach) private var reach
    @Environment(\.layoutProfile) private var layoutProfile
    let shown: ShellRailRow
    var tabs = true
    let select: (ShellRailRow) -> Void
    @State private var kept: [KeptPage] = []
    @State private var openings: [String: PartFace.Opened] = [:]

    private struct KeptPage: Identifiable, Equatable {
        let id: String
        let item: SidebarItem
        let ownPage: String?
        let row: ShellRailRow

        init(_ row: ShellRailRow) {
            let ownPage: String? = if case .page(let id) = row { id } else { nil }
            let item: SidebarItem = if case .item(let chosen) = row { chosen } else { .ownPage }
            self.id = ownPage.map { SurfaceLayout.pagePrefix + $0 } ?? item.rawValue
            self.item = item
            self.ownPage = ownPage
            self.row = row
        }
    }

    private var current: KeptPage { KeptPage(shown) }
    private var item: SidebarItem { current.item }
    private var ownPage: String? { current.ownPage }
    private var identity: String { current.id }
    private var showingChat: Bool { shown == .item(.chat) }

    private var keeping: [KeptPage] {
        guard !showingChat else { return kept }
        return Array(([current] + kept.filter { $0.id != identity }).prefix(Self.keptPages))
    }

    private var reached: KeptPage? {
        guard !quietOffscreenRead, let row = reach?.row, row != shown, row != .item(.chat) else { return nil }
        if case .divider = row { return nil }
        return KeptPage(row)
    }

    private var laid: [KeptPage] { quietOffscreenRead ? [] : (reach?.laid ?? []).map(KeptPage.init) }

    private var drawn: [KeptPage] {
        var pages = keeping
        for page in [reached].compactMap({ $0 }) + laid where !pages.contains(where: { $0.id == page.id }) { pages.append(page) }
        return pages
    }

    private var place: KeptPage? {
        if !showingChat { return current }
        return quietOffscreenRead ? nil : kept.first ?? reached ?? laid.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if let place {
                Group {
                    if let notice = appModel.panelStaleNotice(for: place.item) {
                        StalePanelNotice(text: notice)
                            .padding(.horizontal, NativeAgentSpacing.md)
                            .padding(.top, NativeAgentSpacing.sm)
                    }
                    if tabs, let surface = place.row.surface {
                        let pages = surface.tabs(appModel, profile: layoutProfile)
                        if !pages.isEmpty {
                            ShellSurfaceTabs(surface: surface, pages: pages, shown: place.row, select: select)
                                .padding(.top, NativeAgentSpacing.md)
                                .pageColumn()
                        }
                    }
                }
                .modifier(ShellPlaceChrome(shown: !showingChat))
            }
            ShellPageSpace {
                ShellRoom {
                    if quietOffscreenRead {
                        if !showingChat {
                            ShellPageContent(item: item, ownPage: ownPage)
                                .id(identity)
                                .transition(NativeAgentMotion.fadeIn)
                        }
                    } else {
                        let leaning = reach?.near == true ? reached?.id : nil
                        ForEach(drawn.sorted { $0.id < $1.id }) { page in
                            let visible = !showingChat && page.id == identity
                            ShellHeld(shown: visible) {
                                ShellPageContent(item: page.item, ownPage: page.ownPage)
                                    .background(ShellPageFocusRelease(shown: visible))
                                    .faceStage(\.facePageStage, shown: visible, reached: !visible && page.id == leaning)
                                    .animation(visible ? NativeAgentMotion.crossfade : nil) {
                                        $0.opacity(visible ? 1 : 0)
                                    }
                                    .allowsHitTesting(visible)
                                    .accessibilityHidden(!visible)
                                    .accessibilityElement(children: visible ? .contain : .ignore)
                            }
                            .transition(NativeAgentMotion.fadeIn)
                        }
                    }
                }
                .animation(nil, value: identity)
                .background(ShellFocusKeeper())
            }
            .onPreferenceChange(AskBarOpening.self) { openings = $0 }
            .onChange(of: keeping, initial: true) { _, now in kept = now }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let place, !quietOffscreenRead {
                    let page = place.ownPage ?? SidebarItem.doorPage(place.item)
                    let address = AskBarAddress(page: place.id, id: page, opened: page.flatMap { openings[$0] })
                    ShellAskBar(address: address)
                        .id(address.place)
                        .padding(.bottom, NativeAgentSpacing.sm)
                        .pageColumn()
                        .modifier(ShellPlaceChrome(shown: !showingChat))
                }
            }
        }
    }
}

private let roomyPage = CGSize(width: 700, height: 560)

struct ShellPageSpace<Room: View>: View {
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let room: Room

    init(@ViewBuilder room: () -> Room) { self.room = room() }

    var body: some View {
        GeometryReader { space in
            let height = space.size.height + space.safeAreaInsets.bottom
            room.environment(\.pageHeadScrolls, !quietOffscreenRead && (space.size.width < roomyPage.width || height < roomyPage.height))
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: quietOffscreenRead || reduceTransparency ? 0 : NativeAgentShellLayout.composerClearanceMargin)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var pageHeadScrolls = false
}

private struct ShellPlaceChrome: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        content
            .animation(shown ? NativeAgentMotion.crossfade : nil) { $0.opacity(shown ? 1 : 0) }
            .allowsHitTesting(shown)
            .disabled(!shown)
            .accessibilityHidden(!shown)
    }
}

struct ShellPageFocusRelease: NSViewRepresentable {
    let shown: Bool

    func makeCoordinator() -> Held { Held() }
    func makeNSView(context: Context) -> Mark { Mark() }

    func updateNSView(_ view: Mark, context: Context) {
        let was = context.coordinator.shown
        context.coordinator.shown = shown
        guard was, !shown, let window = view.window else { return }
        let responder = window.firstResponder
        let text = responder as? NSTextView
        let field = text?.isFieldEditor == true ? text?.delegate as? NSView : nil
        guard let held = field ?? responder as? NSView else { return }
        let page = view.convert(view.bounds, to: nil)
        var inside: NSView? = held
        while let candidate = inside, !page.contains(candidate.convert(candidate.bounds, to: nil)) { inside = candidate.superview }
        if inside != nil { window.makeFirstResponder(nil) }
    }

    final class Held {
        var shown = true
    }

    final class Mark: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
