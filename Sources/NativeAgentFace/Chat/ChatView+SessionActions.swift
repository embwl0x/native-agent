import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+SessionActions.swift` | Conversation export; saved transcript and speech remain body-owned |

extension ChatView {
    func showToast(_ message: String) { draft.notes.show(message) }

    func exportCurrentChat(onCommitted: @escaping () -> Void = {}) {
        let session = appModel.activeChatSessionId
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Export here"
        panel.message = "Choose where to save this conversation as text."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        Task {
            guard (try? await FaceNativePanel.choose(panel)) == .OK, let destination = panel.url else { return }
            let folder = destination.lastPathComponent
            let name = appModel.chatRow(session)?.title ?? "This conversation"
            do {
                _ = try await appModel.exporting(name, to: folder) {
                    let grant = try await Task.detached {
                        let held = destination.startAccessingSecurityScopedResource()
                        defer { if held { destination.stopAccessingSecurityScopedResource() } }
                        return ResourceGrant(id: UUID(), name: destination.lastPathComponent,
                                             bookmark: try destination.bookmarkData(), writable: true)
                    }.value
                    let request = ConversationExportRequest(session: session, format: "markdown", destination: grant)
                    guard case .artifact(let artifact) = try await appModel.checkedFaceAct(.exportConversation(request)) else {
                        throw appModel.chatProtocolFailure("the exported conversation artifact.")
                    }
                    return artifact
                } ended: { artifact in
                    let saved = "Exported to " + folder + "/" + artifact.name + "."
                    return artifact.warnings.isEmpty ? SystemToast(kind: .success, text: saved, autoDismissAfter: 5)
                        : SystemToast(kind: .warn, text: saved + " " + artifact.warnings.joined(separator: "; "), autoDismissAfter: 8)
                }
                onCommitted()
            } catch { return }
        }
    }
}
