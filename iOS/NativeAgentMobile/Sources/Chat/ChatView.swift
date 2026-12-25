import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ChatView.swift` | The chat put together from its header, notices, transcript and box, none of which this draws again; its own work is going to a conversation, or to one message in it (once its history is here, or said to be gone), and which one is open |

struct ChatView: View {
    @Environment(PairedMacClient.self) var bridgeClient
    @Environment(VoiceOutputController.self) var voiceOutput
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ChatRuntimeControls.fileAccessKey) private var fileAccess = "auto"
    @State var box = ChatBox()
    @State var transcript = MobileTranscriptHandle()
    @State var wasAway = false
    let store = ChatStore.shared
    let sync = iCloudSyncEngine.shared

    var body: some View {
        followed
            .task { await restoreConversation() }
            .onAppear {
                PhoneRoom.shared.composer = box
                PhoneRoom.shared.answer = { [weak box, bridgeClient] ask, target in
                    box?.answer(ask, for: target, using: bridgeClient)
                }
                conversationAppeared()
            }
            .onChange(of: scenePhase, conversationSceneChanged)
            .onDisappear(perform: conversationDisappeared)
            .onChange(of: PhoneRoom.shared.notified) { consumeNotifiedChatSessionIfNeeded() }
            .onChange(of: store.mainConversation, initial: true) { _, main in
                if let main { PhoneRoom.mainConversation = main }
            }
            .onMessage(NativeAgentDeepLinkSendHook.Staged.self) { _ in
                NativeAgentDeepLinkSendHook.deliverPending(to: store, client: bridgeClient, controls: .phone)
            }
            .onChange(of: openPlace, initial: true) { _, place in
                if let place { SharedChatInbox.openPlace = place }
            }
            .onChange(of: box.presented) { transcript.controller?.visibilityChanged() }
            .background {
                if let picker = box.picker {
                    MobileAttachmentPresentation(box: box, transcript: transcript, picker: picker)
                        .id(ObjectIdentifier(picker))
                }
            }
    }

    private var followed: some View {
        parts
            .onChange(of: sync.sessions.isEmpty) { _, empty in if !empty { store.importSharedItems() } }
            .onChange(of: sync.sessions) { reconcilePublishedChatSessions() }
            .onChange(of: VoiceLine.shared.phase) { _, phase in if phase == .closed { adoptMainSessionFromSnapshots() } }
            .onChange(of: sync.chatAnchor) { adoptMainSessionFromSnapshots() }
            .onChange(of: box.isPreparing) { _, isPreparing in
                guard !isPreparing else { return }
                adoptMainSessionFromSnapshots()
                box.restore()
            }
            .onChange(of: box.hasDraft) { _, hasDraft in if !hasDraft { adoptMainSessionFromSnapshots(afterClearingDraft: true) } }
            .onChange(of: box.isFocused) { _, isFocused in if !isFocused { adoptMainSessionFromSnapshots() } }
            .onChange(of: store.unsettledHere.map(\.id)) { adoptMainSessionFromSnapshots(afterClearingDraft: true) }
            .onChange(of: store.isLoading) { _, isLoading in if !isLoading { reconcilePublishedChatSessions() } }
            .onChange(of: store.sessionSwitchGeneration) {
                box.restore()
            }
            .onChange(of: store.selectedSessionID) {
                voiceOutput.stop()
                if transcript.sought?.session != store.selectedSessionID { transcript.endSeek() }
                box.restore()
            }
            .onChange(of: store.isSwitchingSession) { _, isSwitching in
                guard !isSwitching else { return }
                store.importSharedItems()
                consumeNotifiedChatSessionIfNeeded()
                adoptMainSessionFromSnapshots()
            }
    }

    private var parts: some View {
        VStack(spacing: 0) {
            ChatHeader(transcript: transcript).gesture(PhoneDrawerSwipe(opening: true))
            ChatNotices(transcript: transcript)
            ChatTranscript(transcript: transcript)
                .gesture(PhoneDrawerSwipe(opening: true))
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .overlay(alignment: .bottomTrailing) { ChatLatestButton(transcript: transcript) }
                .safeAreaInset(edge: .bottom, spacing: NativeAgentMobileTheme.Spacing.md) {
                    MobileTranscriptBottomBar(transcript: transcript, content: ChatFoot(box: box, transcript: transcript))
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { transcript.roomHeight = $0 }
        }
        .background { AliveChatRoom(store: store) }
        .tint(AlivePalette.text)
    }

    private var openPlace: SharedChatPlace? {
        guard let session = store.selectedSessionID ?? store.mainConversation, let pairing = store.currentPairing else { return nil }
        let title = sync.sessions.first(where: { $0.id == session })?.displayTitle.trimmedNonEmpty
        return SharedChatPlace(sessionID: session, title: title ?? "Your open conversation", pairing: pairing,
                               metadata: try? ChatRuntimeControls.phone(fileAccess: fileAccess).metadata(transport: "icloud"))
    }

    func consumeNotifiedChatSessionIfNeeded() {
        guard !store.isSwitchingSession, let asked = PhoneRoom.shared.notified else { return }
        let sessionID = asked.session
        PhoneRoom.shared.notified = nil
        if sessionID == store.mainConversation {
            MobileChatSelectionIntent.followMain()
        } else {
            MobileChatSelectionIntent.selectSession(sessionID)
        }
        store.switchSession(
            to: sessionID,
            using: bridgeClient
        )
        if let id = asked.destination, transcript.sought?.destination == id { return }
        transcript.endSeek()
        guard let message = asked.message else { return }
        transcript.go(to: MobileTranscriptRow.key(message), in: sessionID, destination: asked.destination)
    }

    func adoptMainSessionFromSnapshots(afterClearingDraft: Bool = false) {
        guard VoiceLine.shared.phase == .closed, transcript.sought == nil else { return }
        let isInitialBinding = store.selectedSessionID == nil
            && MobileChatSelectionIntent.explicitlySelectedSessionID == nil
        let destination = isInitialBinding ? store.openingConversation : sync.availableChatAnchorID
        guard !store.isSwitchingSession,
              !box.hasDraft || isInitialBinding,
              !box.isFocused || afterClearingDraft || isInitialBinding,
              !store.isLoading, !box.isPreparing,
              !store.unsettledHere.contains(where: { !isInitialBinding || $0.preparedMessage != nil }),
              let destination,
              isInitialBinding || !store.begunHere.contains(where: { $0 == store.selectedSessionID }) else { return }
        guard MobileChatSelectionIntent.explicitlySelectedSessionID == nil,
              store.selectedSessionID != destination else { return }
        if isInitialBinding {
            if !store.begunHere.contains(destination) {
                store.placeQueuedSends(in: destination)
            } else {
                store.setSelectedSessionID(destination)
                store.scheduleQueuedSendDrain()
                return
            }
        }
        store.switchSession(to: destination, using: bridgeClient)
    }

    private func reconcilePublishedChatSessions() {
        store.acknowledgePublishedSessions(Set(sync.sessions.map(\.id)))
        adoptMainSessionFromSnapshots()
    }
}
