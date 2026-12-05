import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+Conversation.swift` | Conversation, read availability, composer and cross-surface observation |

extension ChatView {
    @ViewBuilder
    var chatColumn: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                ChatRoomHeaderView()
                chatRoom
                    .overlay(alignment: .bottomTrailing) {
                        if chatPageIsVisible { latestPillOverlay }
                    }
            }
                .onChange(of: transcriptLatestRequest) { _, _ in
                    guard chatPageIsVisible else { return }
                    transcriptHandle.goToLatest()
                }
                // Quiet offscreen reads must not load shared state, prime auto-read or move the transcript.
                .liveTask {
                    await appModel.loadChatState()
                    transcriptLatestRequest &+= 1
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ChatComposerDock(
                        toasts: toasts,
                        voiceInput: voiceInput,
                        voiceSessionId: voiceSessionId,
                        isCapturing: isCapturing,
                        composerCardState: composerCardState,
                        turnCardClearanceStore: turnCardClearanceStore,
                        inputFocused: $inputFocused,
                        onToggleVoice: toggleVoice,
                        onDiscardVoice: discardDictation,
                        onCaptureScreen: captureScreen,
                        onAttach: pickFileToAttach,
                        onSend: send,
                        onSlashCommand: { handleSlashCommand($0) },
                        onDrop: { handleDrop(providers: $0) },
                        composeVoiceDraft: { composeVoiceDraft($0) },
                        onShowToast: showToast
                    )
                }
                // Exclude the reading viewport from mood tint to preserve readability.
                .moodTintProseGuard(
                    columnWidth: NativeAgentShellLayout.roomColumn, visible: chatPageIsVisible
                )
        }
        // Inset chrome must not widen the column beyond the space the shell gives it.
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog(
            "Clear all messages in this session?",
            isPresented: clearConfirmationBinding,
            titleVisibility: .visible
        ) {
            Button("Clear Messages", role: .destructive) {
                guard let sessionId = clearConfirmation.consumeConfirmation() else { return }
                Task { await appModel.clearActiveChatMessages(sessionId: sessionId) }
            }
            Button("Cancel", role: .cancel) {
                clearConfirmation.cancel()
            }
        }
        .contentShape(Rectangle())
        // Hidden chat must publish no commands; callback guards also reject stale scene actions.
        .focusedSceneValue(\.chatCommandActions, chatPageIsVisible ? ChatFocusedCommandActions(
            send: { if chatPageIsVisible { send() } },
            attach: { if chatPageIsVisible { pickFileToAttach() } },
            toggleVoice: { if chatPageIsVisible { toggleVoice() } },
            focusComposer: { if chatPageIsVisible { inputFocused = true } },
            focusTranscriptSearch: { if chatPageIsVisible { transcriptHandle.showFind() } },
            findNext: { if chatPageIsVisible { transcriptHandle.findNext() } },
            findPrevious: { if chatPageIsVisible { transcriptHandle.findPrevious() } }
        ) : nil)
    }

    private var chatRoom: some View {
        ChatTranscriptRoom(sessionID: appModel.activeChatSessionId, clearance: turnCardClearanceStore, handle: transcriptHandle)
    }
}

struct ChatRoomHeaderView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.layoutProfile) private var layoutProfile

    private var inSimple: Bool { layoutProfile == SimpleViewMode.simple }

    private var shellPendingApprovalCount: Int? {
        appModel.face.slot(.counts).select("approvals.waitingCount", as: CountsFace.self) { $0?.approvals.waitingCount }
    }

    private var shellConversationRead: ChatShellStatus.ConversationRead {
        let session = appModel.activeChatSessionId
        guard !session.isEmpty else {
            return appModel.chatRestoreIssue != nil ? .unavailable : .missing
        }
        return appModel.face.slot(.conversation(session: session)).select("shellStatus", as: ConversationFace.self) { face in
            guard let face else { return .missing }
            switch face.state {
            case .waiting(let on): return .waiting(on)
            case .unavailable: return .unavailable
            case .ready:
                return face.attachments.contains { $0.kind == "trouble" } ? .trouble : .ready
            }
        }
    }

    private var shellStatus: ChatShellStatus {
        .make(
            pendingApprovals: shellPendingApprovalCount,
            approvalError: appModel.face.slot(.counts).select("approvals.error", as: CountsFace.self) { $0?.approvals.error },
            conversation: shellConversationRead
        )
    }

    private var chatContactName: String? {
        appModel.face.slot(.conversation(session: appModel.activeChatSessionId))
            .select("contactName", as: ConversationFace.self) { $0?.contactName }
    }

    var body: some View {
        VStack(spacing: 0) {
            InboxStripContainer { notes in
                ShellRoomHeader(
                    name: chatContactName ?? appModel.agentDisplayName,
                    status: shellStatus,
                    onNewChat: inSimple
                        ? { Task { await appModel.newChatSession() } }
                        : nil,
                    notes: notes,
                    work: inSimple ? nil : WorkPaneHeaderButton()
                )
                .background {
                    if !inSimple {
                        ShellSheet()
                            .ignoresSafeArea(edges: .top)
                    }
                }
            }
            .environment(appModel)
        }
    }
}

struct ChatComposerDock: View {
    let toasts: ChatToastQueue
    let voiceInput: FaceVoiceInput
    let voiceSessionId: String
    let isCapturing: Bool
    let composerCardState: ComposerShellState
    let turnCardClearanceStore: ChatTurnCardClearance
    @FocusState.Binding var inputFocused: Bool
    let onToggleVoice: () -> Void
    let onDiscardVoice: () -> Void
    let onCaptureScreen: () -> Void
    let onAttach: () -> Void
    let onSend: () -> Void
    let onSlashCommand: (String) -> Void
    let onDrop: ([NSItemProvider]) -> Void
    let composeVoiceDraft: (String) -> Void
    let onShowToast: (String) -> Void

    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatPageIsVisible) private var chatPageIsVisible
    @Environment(\.layoutProfile) private var layoutProfile
    @State private var runningSessionNavigationGeneration: UInt = 0

    private var inSimple: Bool { layoutProfile == SimpleViewMode.simple }

    private func goToRunningSession(_ sessionId: String) {
        runningSessionNavigationGeneration &+= 1
        let generation = runningSessionNavigationGeneration
        Task { @MainActor in
            await appModel.selectChatSession(id: sessionId)
            let navigated = appModel.activeChatSessionId == sessionId
            guard runningSessionNavigationGeneration == generation else { return }
            if !navigated {
                onShowToast(appModel.statusText)
            }
        }
    }

    var body: some View {
        let activeSessionId = appModel.activeChatSessionId
        let pendingAttachments = appModel.chatPendingAttachments[activeSessionId] ?? []
        let draft = appModel.composerDraft(for: activeSessionId)
        let screenCaptureAllowed = appModel.settingsScreenCaptureEnabled == true
        let activeSessionIsRunning = appModel.isBusy || appModel.isChatStreaming
        let isRoutingSaving = appModel.providerSavingChatBrain || composerCardState.savingChoice
        let placeholder = ChatShellCopy.composerPlaceholder(agentName: appModel.agentAddressName)

        VStack(spacing: 0) {
            ZStack {
                if let toast = toasts.current {
                    HouseGlassContainer(spacing: 0) {
                        NoticePill(text: toast)
                            .accessibilityIdentifier("chat.composer.bottom-toast")
                    }
                    .padding(.horizontal)
                    .padding(.bottom, NativeAgentSpacing.xs)
                    .transition(NativeAgentMotion.fade)
                }
            }
            .animation(
                Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion),
                value: toasts.current
            )

            HouseGlassContainer(spacing: ChatComposerTray.gap * 2) {
                VStack(spacing: 0) {
                    ChatComposerTray(
                        attachments: pendingAttachments,
                        onRemoveAttachment: { id in
                            var updated = appModel.chatPendingAttachments[activeSessionId] ?? []
                            updated.removeAll { $0.id == id }
                            appModel.chatPendingAttachments[activeSessionId] = updated
                        },
                        onGoTo: goToRunningSession
                    )

                    ChatComposerInput(
                        draft: draft,
                        placeholder: placeholder,
                        isActive: chatPageIsVisible,
                        recipient: inSimple ? appModel.agentAddressName : nil,
                        voiceInput: voiceInput,
                        voiceSessionId: voiceSessionId,
                        activeSessionId: activeSessionId,
                        screenCaptureAllowed: screenCaptureAllowed,
                        screenCaptureDisabled: activeSessionIsRunning || isCapturing || !screenCaptureAllowed,
                        pendingAttachmentCount: pendingAttachments.count,
                        hasPendingAttachments: !pendingAttachments.isEmpty,
                        isRunning: activeSessionIsRunning,
                        isCapturing: isCapturing,
                        isRoutingSaving: isRoutingSaving,
                        inputFocused: $inputFocused,
                        onToggleVoice: onToggleVoice,
                        onDiscardVoice: onDiscardVoice,
                        onCaptureScreen: onCaptureScreen,
                        onAttach: onAttach,
                        onStop: { appModel.stopChatStream() },
                        onSend: onSend,
                        onSlashCommand: onSlashCommand,
                        onDrop: onDrop,
                        composeVoiceDraft: composeVoiceDraft
                    )
                    .environment(turnCardClearanceStore)
                    .environment(composerCardState)
                }
            }
            .overlay(alignment: .top) {
                ChatTurnCardInset(store: turnCardClearanceStore)
                    .alignmentGuide(.top) { $0[.bottom] }
            }
            .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .topLeading)
            .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
            .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
            .frame(maxWidth: .infinity, alignment: NativeAgentShellLayout.roomAlignment)
            .padding(.bottom, 24)
        }
        .onGeometryChange(for: CGFloat?.self) { [chatPageIsVisible] in
            chatPageIsVisible ? $0.size.height : nil
        } action: { height in
            if let height { turnCardClearanceStore.measuredComposerHeight = height }
        }
    }
}

/// Only the transcript room observes conversation availability and empty-state membership.
private struct ChatTranscriptRoom: View {
    let sessionID: String
    let clearance: ChatTurnCardClearance
    let handle: TranscriptDocumentHandle
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatPageIsVisible) private var chatPageIsVisible
    @State private var isRetrying = false
    private var inlineCards: CardControls { CardControls.shared }
    private var state: FaceReadState? {
        appModel.face.slot(.conversation(session: sessionID)).select("state", as: ConversationFace.self) { $0?.state }
    }
    private var knownEmpty: Bool? {
        let id = sessionID
        return appModel.face.slot(.sessions).select("empty:\(sessionID)", as: SessionListFace.self) {
            guard let value = $0, value.allIDs.contains(id) else { return nil }
            return value.emptyIDs.contains(id)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if sessionID.isEmpty, let issue = appModel.chatRestoreIssue {
                Text(issue).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                Button(isRetrying ? "Opening conversation…" : "Try opening again") {
                    guard !isRetrying else { return }
                    isRetrying = true
                    Task {
                        defer { isRetrying = false }
                        await appModel.loadChatState()
                    }
                }
                .disabled(isRetrying)
            } else {
                if case .unavailable(let failure)? = state {
                    Text(failure.localizedDescription).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    Button(isRetrying ? "Reading conversation…" : "Try reading again") {
                        guard !isRetrying else { return }
                        isRetrying = true
                        Task {
                            defer { isRetrying = false }
                            await appModel.refreshChatFace(.session(sessionID))
                        }
                    }
                    .disabled(isRetrying)
                }
                // One place for the document, so a change of read state never rebuilds it.
                if case .ready? = state, knownEmpty == true {
                    emptyRoom
                } else {
                    document
                        .overlay {
                            if case .waiting(let on)? = state { ProgressView("Waiting on " + on + "…") }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(FaceObservation(demand: sessionID.isEmpty ? nil : .key(.conversation(session: sessionID))))
    }

    private var document: some View {
        TranscriptDocumentView(sessionID: sessionID, bottomInset: clearance.clearance, handle: handle)
            .ignoresSafeArea(.container, edges: .bottom)
            .environment(\.transcriptOpenSettings) { [inlineCards] in inlineCards.openPage(.settings) }
    }

    private var emptyRoom: some View {
        GeometryReader { geometry in
            ScrollView {
                let readiness = appModel.providerReadiness
                VStack(spacing: 0) {
                    switch readiness {
                    case .loading: ProgressView("Checking providers…")
                    case .unavailable(let reason): NativeEmptyState(title: "Providers unavailable", detail: reason)
                    case .needsConnection: EmptyView()
                    case .ready:
                        ShellEmptyRoom(personaName: appModel.agentDisplayName) { suggestion in
                            ChatEmptyStateSuggestionAction.apply(suggestion, model: appModel, activeSessionID: sessionID)
                        }
                    }
                    if chatPageIsVisible {
                        ChatProviderConnectEmptyState(needsConnection: readiness == .needsConnection) { inlineCards.openPage(.providers) }
                            .id(sessionID)
                    }
                }
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .bottom)
            }
        }
        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
        .frame(maxWidth: NativeAgentShellLayout.roomColumn)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
