import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `MemoriesFaceNavigation.swift` | Where a link into Memories lands: a memory, a waiting or a let-go proposal opened in place on the page, the graph and upkeep in their sheets, and a search asked from outside put in the page's own field |

@MainActor
struct MemoriesFaceNavigation: ViewModifier {
    var initialQuery: String?
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.quietRailTab) private var drawnTab
    @State private var target: MemoriesFaceTarget?
    @State private var showing = false
    @State private var openedFor: UUID?

    private var tab: String { ShellRailTabStore.shared.value(for: .memories, default: "memories") }
    private var page: FacePageSession { appModel.pageSessions.page("memories") }

    func body(content: Content) -> some View {
        let shownTarget = target
        return Group {
            if offscreen, drawnTab == "knowledge" { KnowledgeGraphView() } else { content }
        }
        .pageSheet(isPresented: $showing, onDismiss: {
            if !offscreen { ApplicationLifetime.shared.detailDismissed(parent: "memories", readID: openedFor) }
            ShellRailTabStore.shared.set("memories", for: .memories)
            target = nil
        }) { destination(shownTarget) }
        .onChange(of: tab, initial: true) { _, value in
            guard !offscreen, value == "knowledge" else { return }
            open(MemoriesFaceTarget.graph.row)
        }
        .onChange(of: appModel.pendingMemoryFaceTarget, initial: true) { _, value in
            guard !offscreen, let value else { return }
            appModel.pendingMemoryFaceTarget = nil
            open(value.item)
        }
        .onChange(of: appModel.pendingPaletteDestination, initial: true) { _, value in
            guard !offscreen, case .memory(let id)? = value else { return }
            appModel.pendingPaletteDestination = nil
            open(MemoriesFaceTarget.memory(id).row)
        }
        .onAppear { if !offscreen, let initialQuery { page.asked = initialQuery } }
    }

    @ViewBuilder private func destination(_ target: MemoriesFaceTarget?) -> some View {
        if target == .upkeep {
            PageSheetHost(title: nil, onDone: { showing = false }) {
                ScrollView { MemoryUpkeepPanel().padding(NativeAgentSpacing.lg) }
            }
            .onChange(of: ApplicationLifetime.shared.navigationReadID, initial: true) { _, id in
                ApplicationLifetime.shared.detailApplied(parent: "memories", page: "memories", item: "upkeep", readID: id)
            }
            .onDisappear { ApplicationLifetime.shared.detailRemoved(page: "memories", item: "upkeep") }
        } else {
            PageSheetHost(title: nil, onDone: { showing = false }) {
                KnowledgeGraphView().padding(.vertical, NativeAgentSpacing.lg)
            }
        }
    }

    private func open(_ item: String?) {
        guard let item, let next = MemoriesFaceTarget(row: item) else { return }
        switch next {
        case .memory, .proposal, .rejected:
            showing = false
            page.open = next.row
        case .graph, .upkeep:
            if next == .graph, !page.asked.isEmpty { appModel.pageSessions.page("knowledge").find(page.asked) }
            openedFor = ApplicationLifetime.shared.navigationReadID
            target = next
            showing = true
        }
    }
}
