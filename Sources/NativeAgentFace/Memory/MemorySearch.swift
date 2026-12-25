import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `MemorySearch.swift` | The Memories page's one search field (its words kept with the page, the agent's own search shown in it, Command-F takes the keyboard there), what it found, standing over the list in the list's own rows once the first reading is here, and the page beneath it without its own search rows, made once for each reading of the page (`MemoryPage`): a letter typed draws only the field and what it found |

@MainActor final class MemoryPage {
    nonisolated static let reading = "memories.reading"
    private var source: PartFaceSnapshot?
    private(set) var snapshot: PartFaceSnapshot?
    private(set) var drawn: PartFace?
    private(set) var agentSearch = ""

    func of(_ read: PartFaceSnapshot?) -> MemoryPage {
        guard read != source else { return self }
        source = read
        snapshot = read.map { read in
            .init(part: read.part, version: read.version, sourceEpoch: read.sourceEpoch, status: read.status,
                  face: read.face?.searchless, error: read.error, owed: read.owed, levers: read.levers?.searchless, keyLevers: read.keyLevers?.searchless,
                  pageRevision: read.pageRevision, presentingTurn: read.presentingTurn, leaving: read.leaving, glass: read.glass, host: read.host)
        }
        drawn = snapshot?.drawnFace
        agentSearch = read?.drawnFace?.allRows.first { $0.control?.call?.action == "memories.search" }?.control?.text ?? ""
        return self
    }
}

struct MemorySearchField: View {
    let session: FacePageSession
    let agentSearch: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var offscreen
    @State private var focus = 0

    var body: some View {
        NativeSearchField(text: Binding(get: { session.asked }, set: { session.asked = $0 }), prompt: "Search what I remember",
                          identifier: "memories.search", accessibilityLabel: "Search what I remember", focus: focus)
            .faceInput()
            .background {
                Button("") { focus += 1 }.keyboardShortcut("f", modifiers: .command).hidden().accessibilityHidden(true).faceInput()
            }
            .onAppear { if session.asked.isEmpty { session.asked = agentSearch } }
            .onChange(of: agentSearch) { old, now in
                if !now.isEmpty || session.asked == old { session.asked = now }
            }
            .onChange(of: session.asked) { _, now in if now.isEmpty { letGo() } }
    }

    private func letGo() {
        guard !agentSearch.isEmpty, !offscreen else { return }
        Task {
            do { _ = try await appModel.client.act(.searchMemories(query: "")).checkedValue() }
            catch { appModel.systemToasts.push(error: error.localizedDescription) }
        }
    }
}

struct MemoriesFound: View {
    let page: FacePageSession
    let epoch: UInt64
    let open: (String) -> Void
    let frame: FacePageFrame
    @Binding var answered: Bool
    @Environment(AppModel.self) private var appModel
    @State private var acts = 0

    var body: some View {
        let typed = page.asked.trimmingCharacters(in: .whitespacesAndNewlines)
        ZStack(alignment: .topLeading) {
            if !typed.isEmpty {
                FaceItemView(item: "found", revision: "\(epoch).\(acts)", query: typed,
                             door: appModel.pageDoor(page: MemoryPage.reading, open: open, acted: { acts += 1 }),
                             session: appModel.pageSessions.page(MemoryPage.reading + "/found"), filters: false, frame: frame) { _ in
                    answered = true
                }
                .faceSearch(following: "Looking for more…")
            }
        }
        .onChange(of: typed.isEmpty) { _, empty in if empty { answered = false } }
        .onDisappear { answered = false }
    }
}
