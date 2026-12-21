import CoreGraphics
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleShellView.swift` | Simple's local selection draws contact and helper slots beside chat, and a thing the user clicked to look at in their place, for the conversation or contact thread whose transcript drew it, until Close or the conversation or slot changes (an offscreen drawing never reads or changes it); every other page shows in place, the covered chat held at the size it last showed at |

struct SimpleShellView: View {
    enum Pane: Hashable { case agent, contact(String), helper(String) }
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Binding var pane: Pane
    let shown: ShellRailRow
    let choose: (ShellSurface, [ShellRailRow]) -> Void
    let select: (ShellRailRow) -> Void
    @State private var chatSize = SimpleChatSize()

    private var drawnSession: String {
        if case .contact(let id) = pane { return "contact:" + id }
        return appModel.activeChatSessionId
    }

    var body: some View {
        let inChat = shown == .item(.chat)
        ShellFrame {
            SimpleSidebar(pane: $pane, shown: shown, choose: choose, select: select)
        } detail: {
            let work = WorkPaneState.shared
            let looked = inChat && !quietOffscreenRead && work.looksInPlace ? work.looked(in: drawnSession) : nil
            let showingChat = inChat && pane == .agent && looked == nil
            ShellRoom {
                SimpleChatLayout(visible: showingChat, held: chatSize.held) {
                    ChatView()
                        .faceStage(\.chatStage, shown: showingChat && chatPageIsVisible)
                        .opacity(showingChat ? 1 : 0)
                        .allowsHitTesting(showingChat)
                        .accessibilityHidden(!showingChat)
                        .accessibilityElement(children: showingChat ? .contain : .ignore)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { [chatSize] size in chatSize.held = size }
                }
                if let looked {
                    WorkPaneLookView(thing: looked) { work.endLookInPlace() }
                        .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(looked.id)
                } else if inChat {
                    switch pane {
                    case .agent: EmptyView()
                    case .contact(let id): SimpleContactThread(contactID: id) { pane = .agent }.id(id)
                    case .helper(let id): SimpleHelperRuns(helperID: id) { pane = .agent }.id(id)
                    }
                }
                ShellPlacePage(shown: shown, select: select)
            }
        }
        .faceObservation(.key(.contacts))
        .faceObservation(.key(.helpers))
        .environment(\.layoutProfile, SimpleViewMode.simple)
        .onChange(of: appModel.activeChatSessionId) { _, now in
            pane = .agent
            if !quietOffscreenRead { WorkPaneState.shared.follow(now) }
        }
        .onChange(of: pane) { _, _ in if !quietOffscreenRead { WorkPaneState.shared.endLookInPlace() } }
        .onChange(of: shown) { _, _ in if !quietOffscreenRead { WorkPaneState.shared.endLookInPlace() } }
        .onDisappear {
            pane = .agent
            if !quietOffscreenRead { WorkPaneState.shared.endLookInPlace() }
        }
    }
}

@MainActor private final class SimpleChatSize {
    var held: CGSize?
}

private struct SimpleChatLayout: Layout {
    let visible: Bool
    let held: CGSize?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }, height = proposal.height.flatMap { $0.isFinite ? $0 : nil }
        if let width, let height { return CGSize(width: width, height: height) }
        if visible, let chat = subviews.first { return chat.sizeThatFits(proposal) }
        return CGSize(width: width ?? 0, height: height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(visible ? bounds.size : held ?? bounds.size))
    }
}
