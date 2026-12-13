import SwiftUI
// Blueprint: | `ChatView+DetachedSessionMenu.swift` | `DetachedSessionMenu`: conversation window commands |

struct DetachedSessionMenu: View {
    let sessionID: String
    var body: some View {
        if DetachedChatWindowController.shared.isDetached(sessionID) {
            Button("Bring detached window to front", systemImage: "macwindow.on.rectangle") {
                DetachedChatWindowController.shared.focus(sessionId: sessionID)
            }
            Button("Close detached window", systemImage: "xmark.rectangle") {
                DetachedChatWindowController.shared.close(sessionId: sessionID)
            }
        } else {
            Button("Open in detached window", systemImage: "rectangle.badge.plus") {
                Task { await DetachedChatWindowController.shared.open(sessionId: sessionID, origin: nil) }
            }
        }
    }
}
