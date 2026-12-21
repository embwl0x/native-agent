import Foundation
import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView.swift` | `ChatView`: local composer state, feed demands and mounted lifecycle; stale-panel notice leaves |

struct ChatView: View {
    @Environment(AppModel.self) var appModel
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.chatStage) var chatStage
    var chatPageIsVisible: Bool { chatStage.shown }
    @Environment(\.layoutProfile) var layoutProfile
    var inSimple: Bool { layoutProfile == SimpleViewMode.simple }
    @FacePreference(WorkPaneSnapshot.Preferences.sidebarsHiddenKey) var sidebarsHidden = false
    @AppStorage(WorkPaneSnapshot.Preferences.openKey) var workPaneOpen = false
    var inlineCards: CardControls { CardControls.shared }
    var draft: ChatComposerDraft { appModel.composerDraft(for: appModel.activeChatSessionId) }

    var draftSessionId: String {
        get { draft.sessionId }
    }
    var draftEditedAt: Date {
        get { draft.editedAt }
    }

    var text: String {
        get { draft.text }
        nonmutating set { draft.edit(newValue) }
    }
    var pendingAttachments: [FaceAttachment] {
        get { appModel.chatPendingAttachments[appModel.activeChatSessionId] ?? [] }
        nonmutating set { appModel.chatPendingAttachments[appModel.activeChatSessionId] = newValue }
    }

    @State var sessionSearch = ""
    @State var sessionSearchID = UUID()
    @State var composerClearance = ChatComposerClearance()
    @State var composerCardState = ComposerShellState()
    @Environment(\.quietOffscreenRead) var quietOffscreenRead

    @State var voiceOwner = UUID()
    @State var isCapturing = false
    @State var toasts = ChatToastQueue()
    @FocusState var inputFocused: Bool
    @State var transcriptLatestRequest = 0
    @State var transcriptHandle = TranscriptDocumentHandle()
    var isSubmittingSend: Bool { appModel.chatSubmittingSessions.contains(appModel.activeChatSessionId) }
    @State var clearConfirmation = ChatClearConfirmationState()

    var clearConfirmationBinding: Binding<Bool> {
        Binding(
            get: { clearConfirmation.isPresented },
            set: { isPresented in
                if isPresented {
                    clearConfirmation.request(sessionId: appModel.activeChatSessionId)
                } else {
                    clearConfirmation.cancel()
                }
            }
        )
    }

    private var layoutAvailability: SurfaceLayoutAvailability? {
        appModel.face.slot(.layout).select("chat.layout", as: LayoutFace.self) { $0?.availability }
    }

    var body: some View {
        FacePreferences(keys: [WorkPaneSnapshot.Preferences.sidebarsHiddenKey, "voiceAutoRead"]) { preferenceContent }
    }

    private var preferenceContent: some View {
        GeometryReader { geometry in
            let conversationsWidth = layoutAvailability.map {
                !$0.contentNames("chat", profile: layoutProfile).isEmpty && !sidebarsHidden
                    ? NativeAgentShellLayout.conversationsWidth : 0
            } ?? 0
            let roomWidth = NativeAgentShellLayout.roomColumn
                + NativeAgentShellLayout.roomLeadingInset + NativeAgentShellLayout.roomTrailingInset
            HStack(spacing: 0) {
                if let layoutAvailability, !layoutAvailability.contentNames("chat", profile: layoutProfile).isEmpty && !sidebarsHidden {
                    ChatConversationsColumn(
                        layout: layoutAvailability,
                        sessionSearch: $sessionSearch,
                        sessionSearchID: $sessionSearchID,
                        onPin: { pinSession($0, selectAfterPin: false) },
                        onUnpin: { unpinSession($0) },
                        onRename: { renameSession($0, $1) }
                    )
                }
                chatColumn
                    .frame(minWidth: 380)
                    .modifier(ChatAttachmentDropTarget(
                        isEnabled: chatPageIsVisible,
                        contentTypes: ChatAttachmentTypeResolver.attachmentTypeIdentifiers + chatSessionDropTypes,
                        onDrop: { providers in
                            let attachments = providers.filter { provider in
                                ChatAttachmentTypeResolver.attachmentTypeIdentifiers.contains {
                                    provider.hasItemConformingToTypeIdentifier($0)
                                }
                            }
                            guard !attachments.isEmpty else {
                                return handlePinnedSessionDrop(providers: providers)
                            }
                            handleDrop(providers: attachments)
                            return true
                        }
                    ))
                if !inSimple && workPaneOpen {
                    WorkPane(maximumWidth: Double(max(CGFloat(WorkPane.floorWidth), geometry.size.width - conversationsWidth - roomWidth)))
                        .layoutPriority(1)
                        .transition(NativeAgentMotion.fade)
                }
                if !inSimple && !quietOffscreenRead { WorkPaneAutoOpen() }
                if !quietOffscreenRead { FaceFollowsWatcher() }
            }
        }
        .navigationTitle("Chat")
        .modifier(FaceObservation(demand: .key(.sessions)))
        .modifier(FaceObservation(demand: .key(.layout)))
        .observeDictation(draft, owner: voiceOwner, showToast: showToast)
        .inlineCardSetup(inlineCards, sessionID: appModel.activeChatSessionId, active: chatPageIsVisible)
        .liveOnAppear {
            DispatchQueue.main.async { if chatPageIsVisible { inputFocused = true } }
        }
        .onDisappear { draft.endDictation(owner: voiceOwner) }
        .onChange(of: chatPageIsVisible) { _, visible in
            if !visible { composerCardState.dismiss(); draft.endDictation(owner: voiceOwner) }
        }
        .onChange(of: appModel.activeChatSessionId) { previous, _ in
            composerCardState.dismiss()
            appModel.chatComposerDrafts[previous]?.endDictation(owner: voiceOwner)
        }
        .onChange(of: HUDController.shared.isOn ? nil : appModel.pendingChatReveal, initial: true) { _, asked in
            guard let asked else { return }
            appModel.pendingChatReveal = nil
            transcriptHandle.reveal(asked)
        }
    }

}

extension View {
    @MainActor
    func observeDictation(_ draft: ChatComposerDraft, owner: UUID, showToast: @escaping @MainActor (String) -> Void) -> some View {
        modifier(FaceDictationObservation(draft: draft, owner: owner))
            .onChange(of: draft.voiceInput.errorMessage) { _, message in
                guard let message, draft.voiceInput.errorMessage == message,
                      !draft.dictating || draft.ownsDictation(owner) else { return }
                showToast(message)
                draft.voiceInput.errorMessage = nil
            }
    }
}

struct PanelStaleNoticeView: View {
    let item: SidebarItem
    @Environment(AppModel.self) private var appModel

    var body: some View {
        if let notice = appModel.panelStaleNotice(for: item) {
            StalePanelNotice(text: notice)
        }
    }
}

struct StalePanelNotice: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
                .font(ShellType.caption)
                .foregroundStyle(ShellInk.quiet)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(NativeAgentShell.trouble)
        }
        .padding(.horizontal, NativeAgentSpacing.sm)
        .padding(.vertical, NativeAgentSpacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeAgentShell.quietFill, in: RoundedRectangle(cornerRadius: ShellRadius.control, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Stale data. \(text)")
        .help(text)
    }
}
