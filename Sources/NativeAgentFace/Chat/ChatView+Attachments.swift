import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+Attachments.swift` | `ChatView`: `endDictation`, `toggleVoice`, `captureScreen` |

extension ChatView {
    func endDictation() {
        voiceSessionId = ""
        voiceDraftBeforeListening = ""
        voiceGeneration &+= 1
        voiceInput.discardListening()
    }

    func discardDictation() {
        if voiceSessionId == appModel.activeChatSessionId, draft.manualEditRevision == voiceDraftRevision {
            draft.edit(voiceDraftBeforeListening)
        }
        endDictation()
    }

    func toggleVoice() {
        if voiceInput.isStarting { discardDictation(); return }
        if voiceInput.isListening {
            Task { @MainActor in _ = await finishDictation() }
        } else {
            let startSessionId = appModel.activeChatSessionId
            let startGeneration = voiceGeneration
            Task {
                if !voiceSessionId.isEmpty { _ = await finishDictation() }
                let began = await ChatAttachmentTypeResolver.beginDictation(
                    voiceInput, client: appModel.client, draft: draft,
                    isCurrent: { appModel.activeChatSessionId == startSessionId && voiceGeneration == startGeneration },
                    prepareDraft: { base, revision in
                        voiceDraftBeforeListening = base
                        voiceDraftRevision = revision
                        voiceSessionId = startSessionId
                    },
                    showToast: showToast
                )
                if !began, voiceSessionId == startSessionId, voiceGeneration == startGeneration { voiceSessionId = "" }
            }
        }
    }

    func finishDictation() async -> Bool {
        let listeningSession = voiceSessionId
        let stoppedGeneration = voiceGeneration
        return await ChatAttachmentTypeResolver.finishDictation(
            voiceInput, draft: draft, revision: voiceDraftRevision,
            isCurrent: { listeningSession == appModel.activeChatSessionId
                && voiceSessionId == listeningSession && stoppedGeneration == voiceGeneration },
            base: { voiceDraftBeforeListening }, finished: {
            voiceSessionId = ""
            voiceDraftBeforeListening = ""
        }, attach: { pendingAttachments.append($0) }, showToast: showToast)
    }

    func captureScreen() {
        if !voiceSessionId.isEmpty {
            Task { @MainActor in if await finishDictation() { captureScreen() } }
            return
        }
        guard !isCapturing else { return }
        let captureSessionId = appModel.activeChatSessionId
        guard appModel.beginChatSubmission(captureSessionId) else { return }
        let captured = appModel.readFaceComposer(session: captureSessionId)
        isCapturing = true
        showToast("Capturing screen...")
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
                let settled = appModel.clearFaceAcceptedComposer(.init(captured))
                guard appModel.activeChatSessionId == acceptedSessionId,
                      draftSessionId == acceptedSessionId else { return }
                transcriptLatestRequest &+= 1
                if settled.disposition == .applied {
                    endDictation()
                }
            }, showToast: showToast)
        }
    }

    func composeVoiceDraft(_ transcript: String) {
        draft.dictate(ChatAttachmentTypeResolver.voiceDraft(base: voiceDraftBeforeListening, transcript: transcript),
                      revision: voiceDraftRevision)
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
