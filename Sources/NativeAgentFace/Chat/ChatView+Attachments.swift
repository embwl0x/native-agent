import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+Attachments.swift` | `ChatView`: `toggleVoice`, `captureScreen` |

extension ChatView {
    func settleDictation(before action: @escaping @MainActor () -> Void) -> Bool {
        let session = appModel.activeChatSessionId
        return draft.settleDictation(owner: voiceOwner, model: appModel, toast: showToast) {
            guard appModel.activeChatSessionId == session, chatPageIsVisible else { return }
            action()
        }
    }

    func toggleVoice() {
        draft.toggleVoice(owner: voiceOwner, model: appModel, toast: showToast)
    }

    func captureScreen() {
        if settleDictation(before: captureScreen) { return }
        guard !isCapturing else { return }
        let captureSessionId = appModel.activeChatSessionId
        guard appModel.beginChatSubmission(captureSessionId) else { return }
        let captured = appModel.readFaceComposer(session: captureSessionId)
        isCapturing = true
        showToast("Capturing screen…")
        Task {
            defer {
                isCapturing = false
                appModel.endChatSubmission(captureSessionId)
            }
            await ChatAttachmentTypeResolver.sendScreenshot(captured, client: appModel.client, canSubmit: {
                guard appModel.activeChatSessionId == captureSessionId else {
                    showToast("Screen capture canceled because the chat changed")
                    return false
                }
                return true
            }, submit: { prompt, attachments in
                await appModel.startActiveChatTurn(
                    prompt, attachments: attachments, expectedSessionId: captureSessionId)
            }, accepted: { acceptedSessionId in
                guard acceptedSessionId == captureSessionId else { return }
                _ = appModel.clearFaceAcceptedComposer(.init(captured))
                guard appModel.activeChatSessionId == acceptedSessionId,
                      draftSessionId == acceptedSessionId else { return }
                transcriptLatestRequest &+= 1
            }, showToast: showToast)
        }
    }

    func pickFileToAttach() {
        let destination = appModel.activeChatSessionId
        ChatAttachmentTypeResolver.pickFileToAttach(
            attachFile: { attachLocalFile($0, sessionId: destination) },
            showToast: showToast,
            emptySelectionMessage: "No file selected"
        )
    }

    func attachLocalFile(_ url: URL, sessionId: String) {
        ChatAttachmentTypeResolver.attachLocalFile(url, to: appModel, sessionId: sessionId, showToast: showToast)
    }

    func handleDrop(providers: [NSItemProvider]) {
        ChatAttachmentTypeResolver.attachProviders(providers, appModel: appModel, sessionId: appModel.activeChatSessionId,
                                                   showToast: showToast)
    }
}
