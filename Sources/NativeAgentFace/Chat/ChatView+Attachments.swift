import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+Attachments.swift` | `ChatView`: `toggleVoice`, `captureScreen` |

extension ChatView {
    func toggleVoice() {
        draft.toggleVoice(owner: voiceOwner, model: appModel)
    }

    func captureScreen() {
        if draft.settleDictation(owner: voiceOwner, then: captureScreen) { return }
        let session = appModel.activeChatSessionId
        appModel.showScreen(in: session, while: { appModel.activeChatSessionId == $0 }) {
            if appModel.activeChatSessionId == session { transcriptLatestRequest &+= 1 }
        }
    }

    func pickFileToAttach() {
        ChatAttachmentTypeResolver.pickFileToAttach(for: appModel, sessionId: appModel.activeChatSessionId)
    }

    func handleDrop(providers: [NSItemProvider]) {
        ChatAttachmentTypeResolver.attachProviders(providers, appModel: appModel, sessionId: appModel.activeChatSessionId)
    }
}
