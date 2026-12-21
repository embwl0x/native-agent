import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellPlacePage.swift` | `ShellPlacePage`, the one host every shell draws a place's page in (Advanced, Simple, each HUD pane): its notice, tabs and ask bar, and the last four pages it has shown, most recent first, kept mounted in its room so coming back to one is a change of opacity; only the shown one is visible, hit-testable and exposed to accessibility, each holding the one stage that says whether it is shown (`facePageStage`, set once, so a switch changes no environment value and no enabled state over a page) and a hidden one hidden as Chat is, the focus it held let go when it is left; Chat shows none and keeps them, and the last place's tabs and ask bar stay laid out and hidden under it, so the room keeps its size and a kept page is not measured again by coming back; the page the pointer reaches for (`ShellReach`) is mounted hidden beside them with its stage `reached`, so it reads while the pointer stays and the click is a change of opacity even on a first visit, and it joins the four only when shown; an offscreen drawing draws only the shown page |

struct ShellPlacePage: View {
    private static let keptPages = 4
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.shellReach) private var reach
    let shown: ShellRailRow
    let select: (ShellRailRow) -> Void
    @State private var kept: [KeptPage] = []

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

    private var drawn: [KeptPage] {
        guard let reached, !keeping.contains(where: { $0.id == reached.id }) else { return keeping }
        return keeping + [reached]
    }

    private var place: KeptPage? {
        if !showingChat { return current }
        return quietOffscreenRead ? nil : kept.first ?? reached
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
                    if let surface = place.row.surface {
                        ShellSurfaceTabs(surface: surface, shown: place.row, select: select)
                    }
                }
                .modifier(ShellPlaceChrome(shown: !showingChat))
            }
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
                        ShellPageContent(item: page.item, ownPage: page.ownPage)
                            .background(ShellPageFocusRelease(shown: visible))
                            .faceStage(\.facePageStage, shown: visible, reached: !visible && page.id == leaning)
                            .animation(visible ? NativeAgentMotion.crossfade : nil) {
                                $0.opacity(visible ? 1 : 0)
                            }
                            .allowsHitTesting(visible)
                            .accessibilityHidden(!visible)
                            .accessibilityElement(children: visible ? .contain : .ignore)
                            .transition(NativeAgentMotion.fadeIn)
                    }
                }
            }
            .animation(nil, value: identity)
            .background(ShellFocusKeeper())
            .onChange(of: keeping, initial: true) { _, now in kept = now }
            if let place, !quietOffscreenRead {
                ShellAskBar(page: place.id)
                    .padding(.vertical, NativeAgentSpacing.sm)
                    .pageColumn()
                    .modifier(ShellPlaceChrome(shown: !showingChat))
            }
        }
    }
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

private struct ShellPageFocusRelease: NSViewRepresentable {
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
