import CoreGraphics
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleShellView.swift` | Simple's local selection draws contact and helper slots beside chat; every other page shows in place |

struct SimpleShellView: View {
    enum Pane: Hashable { case agent, contact(String), helper(String) }
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatPageIsVisible) private var chatPageIsVisible
    @Binding var pane: Pane
    let shown: ShellRailRow
    let choose: (ShellSurface, [ShellRailRow]) -> Void
    let select: (ShellRailRow) -> Void

    var body: some View {
        let inChat = shown == .item(.chat)
        ShellFrame {
            SimpleSidebar(pane: $pane, shown: shown, choose: choose, select: select)
        } detail: {
            let showingChat = inChat && pane == .agent
            ZStack {
                SimpleChatLayout(visible: showingChat) {
                    ChatView()
                        .environment(\.chatPageIsVisible, showingChat && chatPageIsVisible)
                        .opacity(showingChat ? 1 : 0)
                        .allowsHitTesting(showingChat)
                        .disabled(!showingChat)
                        .accessibilityHidden(!showingChat)
                        .accessibilityElement(children: showingChat ? .contain : .ignore)
                }
                if inChat {
                    switch pane {
                    case .agent: EmptyView()
                    case .contact(let id): SimpleContactThread(contactID: id) { pane = .agent }.id(id)
                    case .helper(let id): SimpleHelperRuns(helperID: id) { pane = .agent }.id(id)
                    }
                }
                ShellPlacePage(shown: shown, select: select)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .faceObservation(.key(.contacts))
        .faceObservation(.key(.helpers))
        .environment(\.layoutProfile, SimpleViewMode.simple)
        // A conversation the window is sent to is shown itself, not hidden under an agent's or helper's thread left open.
        .onChange(of: appModel.activeChatSessionId) { _, _ in pane = .agent }
        .onDisappear { pane = .agent }
    }
}

private struct SimpleChatLayout: Layout {
    let visible: Bool

    func makeCache(subviews: Subviews) -> CGSize? { nil }
    func updateCache(_ cache: inout CGSize?, subviews: Subviews) {}

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize?) -> CGSize {
        if visible, let chat = subviews.first { return chat.sizeThatFits(proposal) }
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0,
                      height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout CGSize?) {
        if visible { cache = bounds.size }
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(cache ?? .zero))
    }
}
