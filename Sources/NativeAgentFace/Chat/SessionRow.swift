import Foundation
import NativeAgentShared
import SwiftUI

// Blueprint: | `SessionRow.swift` | One finish for a conversation rename on submission, focus loss, Escape or disappearance |

struct SessionRenameRow: View {
    let sessionID: String
    let title: String
    let onRenameEnd: (String?) -> Void
    @State private var draftTitle = ""
    @State private var renaming = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        TextField("Chat name", text: $draftTitle)
            .textFieldStyle(.plain)
            .font(ShellType.labelSemibold)
            .lineLimit(1)
            .focused($titleFocused)
            .accessibilityIdentifier("chat.sidebar.session.rename.\(sessionID)")
            .faceInput()
            .onSubmit { endRename(commit: true) }
            .onKeyPress(.escape) {
                endRename(commit: false)
                return .handled
            }
            .onExitCommand { endRename(commit: false) }
            .onChange(of: titleFocused) { _, focused in
                if !focused { endRename(commit: true) }
            }
            .onAppear {
                draftTitle = title
                renaming = true
                DispatchQueue.main.async { titleFocused = true }
            }
            .onDisappear { endRename(commit: false) }
    }

    private func endRename(commit: Bool) {
        guard renaming else { return }
        renaming = false
        let cleaned = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        onRenameEnd(commit && !cleaned.isEmpty && cleaned != title ? cleaned : nil)
    }
}
