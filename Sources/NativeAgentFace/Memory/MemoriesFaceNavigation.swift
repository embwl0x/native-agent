import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `MemoriesFaceNavigation.swift` | Memory and helper document demands; existing correction/Forget controls and local graph/upkeep destinations |

@MainActor
struct MemoriesFaceNavigation: ViewModifier {
    var initialQuery: String?
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.quietRailTab) private var drawnTab
    @State private var target: FaceDestination?
    @State private var document: DocumentRequest?
    @State private var showing = false
    @State private var openedFor: UUID?

    private var tab: String { ShellRailTabStore.shared.value(for: .memories, default: "memories") }

    func body(content: Content) -> some View {
        let shownTarget = target, shownDocument = document
        return Group {
            if offscreen, drawnTab == "knowledge" { KnowledgeGraphView() } else { content }
        }
        .pageSheet(isPresented: $showing, onDismiss: {
            if !offscreen { ApplicationLifetime.shared.detailDismissed(parent: "memories", readID: openedFor) }
            ShellRailTabStore.shared.set("memories", for: .memories)
            target = nil
            document = nil
        }) { destination(shownTarget, shownDocument) }
        .onChange(of: tab, initial: true) { _, value in
            guard !offscreen, value == "knowledge" else { return }
            open(FaceDestination(page: "memories", item: "graph", session: nil, message: nil))
        }
        .onChange(of: appModel.pendingMemoryFaceTarget, initial: true) { _, value in
            guard !offscreen, let value else { return }
            appModel.pendingMemoryFaceTarget = nil
            open(value)
        }
        .onChange(of: appModel.pendingPaletteDestination, initial: true) { _, value in
            guard !offscreen, case .memory(let id)? = value else { return }
            appModel.pendingPaletteDestination = nil
            open(FaceDestination(page: "memories", item: "memory:" + id, session: nil, message: nil))
        }
        .task {
            guard !offscreen, let initialQuery else { return }
            do { _ = try await appModel.client.act(.searchMemories(query: initialQuery)).checkedValue() }
            catch { appModel.systemToasts.push(error: error.localizedDescription) }
        }
    }

    @ViewBuilder private func destination(_ target: FaceDestination?, _ document: DocumentRequest?) -> some View {
        switch target?.item {
        case "graph":
            PageSheetHost(title: nil, onDone: { showing = false }) {
                KnowledgeGraphView().padding(.vertical, NativeAgentSpacing.lg)
            }
        case "upkeep":
            PageSheetHost(title: nil, onDone: { showing = false }) {
                ScrollView { MemoryUpkeepPanel().padding(NativeAgentSpacing.lg) }
            }
            .onChange(of: ApplicationLifetime.shared.navigationReadID, initial: true) { _, id in
                ApplicationLifetime.shared.detailApplied(parent: "memories", page: "memories", item: "upkeep", readID: id)
            }
            .onDisappear { ApplicationLifetime.shared.detailRemoved(page: "memories", item: "upkeep") }
        default:
            if let document { FaceDocumentReadout(request: document, landingItem: target?.item).id(document.id) }
            else {
                VStack(spacing: 0) {
                    ShellSheetHeader(title: "Memory", onDone: { showing = false })
                    NativeEmptyState(title: "I can't open that memory here", detail: "Choose Done, then choose it again on Memories.")
                }
                .shellSheetFrame(.reading)
            }
        }
    }

    private func open(_ value: FaceDestination) {
        target = value
        openedFor = ApplicationLifetime.shared.navigationReadID
        document = nil
        if let item = value.item {
            if item.hasPrefix("memory:"), item.count > "memory:".count {
                document = DocumentRequest(id: UUID(), subject: .memory(id: String(item.dropFirst("memory:".count)), rejected: false))
            } else if item.hasPrefix("rejected:"), item.count > "rejected:".count {
                document = DocumentRequest(id: UUID(), subject: .memory(id: String(item.dropFirst("rejected:".count)), rejected: true))
            }
        }
        showing = true
    }
}

struct FaceDocumentReadout: View {
    let request: DocumentRequest
    var landingItem: String? = nil
    @Environment(AppModel.self) private var appModel
    @SheetDismiss private var dismiss
    @State private var failure: String?
    @State private var confirmingForget = false
    @State private var forgetting = false
    @State private var text: String?
    @State private var readFailure: String?
    @State private var presence = ReadoutPresence()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShellSheetHeader(title: isMemory ? "Memory" : "Document", onDone: { dismiss() })
            readout
                .padding(NativeAgentSpacing.lg)
                .scrollsInPlace()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .shellSheetFrame(.reading)
        .background {
            if let landingItem, text != nil || readFailure != nil {
                Color.clear.onChange(of: ApplicationLifetime.shared.navigationReadID, initial: true) { _, id in
                    ApplicationLifetime.shared.detailApplied(parent: "memories", page: "memories", item: landingItem,
                        readID: id, failure: readFailure)
                }
                .onDisappear { ApplicationLifetime.shared.detailRemoved(page: "memories", item: landingItem) }
            }
        }
        .confirmationDialog("Forget this memory?", isPresented: $confirmingForget) {
            Button("Forget", role: .destructive) { forget() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if case .memory(let id, _) = request.subject, PresentationChoice.isMemory(id) {
                Text("The agent lets go of what it learned here and starts learning it again from nothing.")
            } else {
                Text("""
                    It leaves recall and what comes to mind, with any copy in the same words. Its words stay on record only so the \
                    agent does not learn it again. The conversations it came from are not changed.
                    """)
            }
        }
        .onAppear { presence.shown = true }
        .onDisappear { presence.shown = false }
    }

    private var isMemory: Bool {
        if case .memory = request.subject { return true }
        return false
    }

    private var readout: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            if let failure { Text(failure).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled) }
            FaceDocumentReader(identity: request.id, presentation: { _ in
                do {
                    let answer = try await appModel.documentPresentation(request.subject)
                    try Task.checkCancellation()
                    text = answer.text
                    readFailure = nil
                    return answer
                } catch {
                    text = nil
                    readFailure = error.localizedDescription
                    throw error
                }
            })
            if let text {
                if case .memory(let id, rejected: false) = request.subject {
                    HStack(spacing: NativeAgentSpacing.sm) {
                        if !PresentationChoice.isMemory(id) {
                            Button("Correct this") { correct(id: id, text: text) }
                        }
                        Spacer(minLength: 0)
                        Button("Forget…", role: .destructive) { confirmingForget = true }.disabled(forgetting)
                    }
                    .font(ShellType.label)
                    .buttonStyle(.shellPlain)
                    .padding(.horizontal, NativeAgentSpacing.pageInset - ShellPlainButtonStyle.wordPad)
                }
            }
        }
    }

    private func forget() {
        guard case .memory(let id, rejected: false) = request.subject, !forgetting else { return }
        forgetting = true
        let close = dismiss, presence = self.presence
        Task {
            defer { forgetting = false }
            do {
                _ = try await appModel.client.act(.forgetMemory(id: id)).checkedCommit()
                if presence.shown { close() }
            } catch { failure = error.localizedDescription }
        }
    }

    private func correct(id: String, text: String) {
        guard appModel.chatDraft(for: appModel.activeChatSessionId).isEmpty else {
            failure = "Chat already has a draft. Send or clear it, then press Correct this again."
            return
        }
        dismiss()
        let draft = """
            Correct what you remember. The memory (id \(id)) says:

            "\(text)"

            What's actually true:
            """
        NotificationCenter.default.post(OpenChatDraftRequest(draft: draft))
    }
}

@MainActor
private final class ReadoutPresence {
    var shown = false
}
