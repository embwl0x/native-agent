import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `ChatView+ConversationEvents.swift` | Spoken replies and resuming at the reading place while the foreground receiver brings changes to the shelf |

extension ChatView {
    func restoreConversation() async {
        await store.restorationTask?.value
        guard !Task.isCancelled else { return }
        store.restore()
        #if DEBUG
        if ChatSample.wants("-chatSampleToast") {
            SystemToastCenter.shared.push(success: "Approved. I'll add it now.", autoDismissAfter: nil)
        }
        if ChatSample.wants("-chatSampleKeyboard") {
            if let words = ChatSample.words(after: "-chatSampleDraft") { box.draft.put(words) }
            await Task.yield()
            box.isFocused = true
        }
        #endif
    }

    func conversationAppeared() {
        ChatStore.visibleStore = store
        VoiceLine.shared.transcript = transcript
        transcript.controller?.visibilityChanged()
        box.restore()
        adoptMainSessionFromSnapshots()
        box.restore()
        consumeNotifiedChatSessionIfNeeded()
        store.importSharedItems()
        store.onReply = { [voiceOutput, weak store, weak transcript] answer in
            guard let store, ChatStore.visibleStore === store else { return }
            if !voiceOutput.speak(answer), UIAccessibility.isVoiceOverRunning, VoiceLine.shared.phase == .closed,
               transcript?.controller?.isSeen == true {
                MobileTranscriptController.announce(iCloudSyncEngine.shared.agentDisplayName + " answered")
            }
        }
        store.onPairingLeft = { [box, voiceOutput] in voiceOutput.stop(); box.empty() }
        store.restore()
        NativeAgentDeepLinkSendHook.deliverPending(
            to: store,
            client: bridgeClient,
            controls: .phone
        )
    }

    func conversationSceneChanged(_ oldPhase: ScenePhase, _ newPhase: ScenePhase) {
        if newPhase == .background { wasAway = true }
        if newPhase == .active {
            if wasAway {
                wasAway = false
                transcript.cameBack()
            }
            store.importSharedItems()
            store.restore()
            adoptMainSessionFromSnapshots()
        }
    }

    func conversationDisappeared() {
        if VoiceLine.shared.transcript === transcript { VoiceLine.shared.transcript = nil }
        if ChatStore.visibleStore === store { ChatStore.visibleStore = nil }
    }
}
