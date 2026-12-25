import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ShellWindow.swift` | `ShellWindow`: Simple and Advanced as one window, differing only in the side column; the one chat, the agent's or helper's thread chosen beside it or by its link (`ShellPane`, `page:home/agent/<id>`), a thing looked at in Simple and the place's page keep their identity when the view changes, and a covered chat is held at the size it last showed at (`ShellHeld`) |

enum ShellPane: Hashable {
    case agent, contact(String), helper(String, entry: String? = nil)

    init?(page: String, item: String?) {
        guard let item else { return nil }
        if page == "bots", let helper = UUID(uuidString: item) {
            self = .helper(helper.uuidString)
            return
        }
        guard page == "home", item.hasPrefix("agent/") else { return nil }
        let id = item.dropFirst("agent/".count)
        guard id.hasPrefix("bot:") else { self = .contact(String(id)); return }
        let parts = id.dropFirst(4).split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, let helper = UUID(uuidString: String(first)) else { return nil }
        if parts.count == 1 { self = .helper(helper.uuidString) }
        else if parts.count == 2, let entry = UUID(uuidString: String(parts[1])) {
            self = .helper(helper.uuidString, entry: entry.uuidString)
        } else { return nil }
    }
}

struct ShellWindow: View {
    let profile: String
    var sidebarHidden = false
    @Binding var pane: ShellPane
    let shown: ShellRailRow
    let choose: (ShellSurface, [ShellRailRow]) -> Void
    let select: (ShellRailRow) -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.shellReach) private var reach

    private var drawnSession: String {
        if case .contact(let id) = pane { return "contact:" + id }
        return appModel.activeChatSessionId
    }

    var body: some View {
        let simple = profile == SimpleViewMode.simple
        let inChat = shown == .item(.chat)
        let work = WorkPaneState.shared
        let looked = simple && inChat && !quietOffscreenRead && work.looksInPlace ? work.looked(in: drawnSession) : nil
        let showingChat = inChat && pane == .agent && looked == nil
        ShellFrame {
            if !sidebarHidden {
                if simple {
                    SimpleSidebar(pane: $pane, shown: shown, choose: chooseSurface, select: select)
                } else {
                    ShellSidebarRail(surface: shown.surface ?? .chat, choose: chooseSurface)
                }
            }
        } detail: {
            ShellRoom {
                ShellHeld(shown: showingChat) {
                    ChatView()
                        .faceStage(\.chatStage, shown: showingChat && chatStage.shown)
                        .animation(showingChat ? NativeAgentMotion.crossfade : nil) { $0.opacity(showingChat ? 1 : 0) }
                        .allowsHitTesting(showingChat)
                        .accessibilityHidden(!showingChat)
                        .accessibilityElement(children: showingChat ? .contain : .ignore)
                }
                if let looked {
                    WorkPaneLookView(thing: looked) { work.endLookInPlace() }
                        .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(looked.id)
                } else if inChat {
                    switch pane {
                    case .agent: EmptyView()
                    case .contact(let id): SimpleContactThread(contactID: id) { leave(.contact(id)) }.id(id)
                    case .helper(let id, _): SimpleHelperRuns(helperID: id) { leave(.helper(id)) }.id(id)
                    }
                }
                ShellPlacePage(shown: shown, select: select)
            }
        }
        .navigationTitle("NativeAgent")
        .modifier(FaceObservation(demand: simple || pane != .agent ? .key(.contacts) : nil))
        .modifier(FaceObservation(demand: simple || pane != .agent ? .key(.helpers) : nil))
        .environment(\.layoutProfile, profile)
        .liveTask(id: profile) { await reach?.layAhead(appModel, profile: profile) }
        .liveTask { await reach?.giveBack() }
        .onChange(of: appModel.activeChatSessionId) { _, now in
            if !quietOffscreenRead { work.follow(now) }
        }
        .onChange(of: pane) { endLook() }
        .onChange(of: shown) { endLook() }
        .onDisappear { endLook() }
    }

    private func chooseSurface(_ surface: ShellSurface, pages: [ShellRailRow]) {
        pane = .agent
        choose(surface, pages)
    }

    private func leave(_ thread: ShellPane) {
        if pane == thread { pane = .agent }
    }

    private func endLook() {
        if !quietOffscreenRead { WorkPaneState.shared.endLookInPlace() }
    }
}
