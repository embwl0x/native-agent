import NativeAgentShared
import SwiftUI
// Blueprint: | `MemoryReading.swift` | One memory, waiting proposal or let-go proposal opened beside the Memories list: the engine's reading of it, read again when memory changes and when the user acts on it, its correction's draft kept with the item; Forget and its confirmation stand under a memory the reading says is still kept |

struct MemoryReading: View {
    let item: String
    let epoch: UInt64
    let open: (String, FacePageSession) -> Void
    let close: () -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var offscreen
    @State private var acts = 0
    @State private var confirmingForget = false
    @State private var forgetting = false
    @State private var failure: String?

    private var session: FacePageSession { appModel.pageSessions.page(MemoryPage.reading + "/" + item) }
    private var forgettable: String? {
        guard case .memory(let id)? = MemoriesFaceTarget(row: item), let face = session.collections.read(item),
              PresentationChoice.isMemory(id) || face.sections.contains(where: { $0.id == "correct" }) else { return nil }
        return id
    }

    var body: some View {
        let readID = ApplicationLifetime.shared.navigationReadID
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            FaceItemView(item: item, revision: "\(epoch).\(acts)",
                         door: appModel.pageDoor(page: MemoryPage.reading, open: { open($0, session) }, acted: { acts += 1 }),
                         session: session, filters: false, observation: readID, frame: FacePageFrame()) { failure in
                guard !offscreen else { return }
                ApplicationLifetime.shared.detailApplied(parent: "memories", page: "memories", item: item, readID: readID, failure: failure)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            if let failure { Text(failure).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            if let id = forgettable {
                HStack {
                    Spacer(minLength: 0)
                    Button("Forget…", role: .destructive) { confirmingForget = true }.disabled(forgetting)
                }
                .font(ShellType.label)
                .buttonStyle(.shellPlain)
                .confirmationDialog("Forget this memory?", isPresented: $confirmingForget) {
                    Button("Forget", role: .destructive) { forget(id) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text(Self.forgetting(id)) }
            }
        }
        .preference(key: AskBarOpening.self, value: ["memories": session.collections.read(item)?.opened
            ?? PartFace.Opened(link: "page:memories/" + item, title: "")])
        .padding(.bottom, NativeAgentSpacing.md)
        .onDisappear {
            if !offscreen {
                ApplicationLifetime.shared.detailRemoved(page: "memories", item: item)
                ApplicationLifetime.shared.detailDismissed(parent: "memories", readID: readID)
            }
        }
    }

    private static func forgetting(_ id: String) -> String {
        if PresentationChoice.isMemory(id) {
            return "I'll forget this choice and learn it afresh."
        }
        return """
            I’ll remove this memory and matching proposals. I keep fingerprints to recognize a repeat. \
            Chats and earlier backups stay as they are.
            """
    }

    private func forget(_ id: String) {
        guard !forgetting else { return }
        forgetting = true
        Task {
            defer { forgetting = false }
            do {
                _ = try await appModel.client.act(.forgetMemory(id: id)).checkedCommit()
                close()
            } catch { failure = error.localizedDescription }
        }
    }
}
