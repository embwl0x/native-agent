import Foundation
import SwiftUI
// Blueprint: | `ChatComposerDraft.swift` | `ChatComposerDraft`: Session-owned draft shared by composers |

@MainActor
@Observable
final class ChatComposerDraft {
    private(set) var text = ""
    private(set) var hasVisibleText = false
    private(set) var sessionId: String
    var editedAt = Date.distantPast
    private(set) var manualEditRevision: UInt64 = 0

    init(sessionId: String) { self.sessionId = sessionId }
    func adopt(session: String) { sessionId = session }

    func edit(_ newText: String) {
        guard text != newText else { return }
        if manualEditRevision == .max { manualEditRevision = 0 }
        else { manualEditRevision += 1 }
        replaceText(newText)
        editedAt = Date()
    }

    func dictate(_ newText: String, revision: UInt64) {
        guard manualEditRevision == revision else { return }
        replaceText(newText)
        editedAt = Date()
    }

    private func replaceText(_ newText: String) {
        guard text != newText else { return }
        text = newText
        let visible = ChatTranscriptPresentation.hasVisibleText(newText)
        if hasVisibleText != visible { hasVisibleText = visible }
    }

    var textBinding: Binding<String> {
        Binding(get: { self.text }, set: {
            let typed = $0 != self.text
            self.edit($0)
            if typed { FaceFollows.shared.personTyped() }
        })
    }
}
