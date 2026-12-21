import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+Conversation.swift` | Conversation, read availability, composer and cross-surface observation |

extension ChatView {
    @ViewBuilder
    var chatColumn: some View {
        ShellRoom(anchor: .topLeading) {
            VStack(spacing: 0) {
                ChatRoomHeaderView()
                ShellRoom {
                    ShellRoom {
                        chatRoom
                            .overlay(alignment: .bottomTrailing) {
                                if chatPageIsVisible { latestPillOverlay }
                            }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        ChatComposerDock(
                            toasts: toasts,
                            voiceInput: draft.voiceInput,
                            isCapturing: isCapturing,
                            composerCardState: composerCardState,
                            composerClearance: composerClearance,
                            inputFocused: $inputFocused,
                            onToggleVoice: toggleVoice,
                            onDiscardVoice: { draft.endDictation(discard: true) },
                            onCaptureScreen: captureScreen,
                            onAttach: pickFileToAttach,
                            onSend: send,
                            onSlashCommand: { handleSlashCommand($0) },
                            onDrop: { handleDrop(providers: $0) },
                            onShowToast: showToast
                        )
                    }
                }
            }
                .onChange(of: transcriptLatestRequest) { _, _ in
                    guard chatPageIsVisible else { return }
                    transcriptHandle.goToLatest()
                }
                .liveTask {
                    await appModel.loadChatState()
                    transcriptLatestRequest &+= 1
                }
                .moodTintProseGuard(
                    columnWidth: NativeAgentShellLayout.roomColumn, visible: chatPageIsVisible
                )
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .confirmationDialog(
            "Clear all messages in this session?",
            isPresented: clearConfirmationBinding,
            titleVisibility: .visible
        ) {
            Button("Clear messages", role: .destructive) {
                guard let sessionId = clearConfirmation.consumeConfirmation() else { return }
                Task { await appModel.clearActiveChatMessages(sessionId: sessionId) }
            }
            Button("Cancel", role: .cancel) {
                clearConfirmation.cancel()
            }
        }
        .contentShape(Rectangle())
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
        ChatTranscriptRoom(sessionID: appModel.activeChatSessionId, clearance: composerClearance, handle: transcriptHandle)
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
            }
            .shellRoomColumn()
            .background {
                if !inSimple {
                    ShellSheet()
                        .ignoresSafeArea(edges: .top)
                }
            }
            .environment(appModel)
        }
    }
}

struct ChatComposerDock: View {
    let toasts: ChatToastQueue
    let voiceInput: FaceVoiceInput
    let isCapturing: Bool
    let composerCardState: ComposerShellState
    let composerClearance: ChatComposerClearance
    @FocusState.Binding var inputFocused: Bool
    let onToggleVoice: () -> Void
    let onDiscardVoice: () -> Void
    let onCaptureScreen: () -> Void
    let onAttach: () -> Void
    let onSend: () -> Void
    let onSlashCommand: (String) -> Void
    let onDrop: ([NSItemProvider]) -> Void
    let onShowToast: (String) -> Void

    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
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
        let shownTurn = appModel.turnPart("turnID", for: activeSessionId) { $0?.turnID }
        let pendingAttachments = appModel.chatPendingAttachments[activeSessionId] ?? []
        let draft = appModel.composerDraft(for: activeSessionId)
        let screenCaptureAllowed = appModel.settingsScreenCaptureEnabled == true
        let activeSessionIsRunning = appModel.isBusy || appModel.isChatStreaming
        let isRoutingSaving = appModel.providerSavingChatBrain || composerCardState.savingChoice
        let placeholder = ChatShellCopy.composerPlaceholder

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
                        onStop: { appModel.stopTurn(shownTurn, in: activeSessionId) },
                        onSend: onSend,
                        onSlashCommand: onSlashCommand,
                        onDrop: onDrop
                    )
                    .environment(composerCardState)
                }
            }
            .faceInput()
            .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .topLeading)
            .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
            .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
            .frame(maxWidth: .infinity, alignment: NativeAgentShellLayout.roomAlignment)
            .padding(.bottom, NativeAgentSpacing.xl)
        }
        .onGeometryChange(for: CGFloat?.self) { [chatPageIsVisible] in
            chatPageIsVisible ? $0.size.height : nil
        } action: { height in
            if let height { composerClearance.measuredComposerHeight = height }
        }
    }
}

private struct ChatTranscriptRoom: View {
    let sessionID: String
    let clearance: ChatComposerClearance
    let handle: TranscriptDocumentHandle
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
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
                ChatRestoreIssueState(issue: issue)
            } else {
                if case .unavailable(let failure)? = state {
                    NativeEmptyState(
                        title: ChatShellCopy.unreadableTitle,
                        detail: failure.localizedDescription,
                        action: ShellStateAction(title: isRetrying ? "Reading conversation…" : "Try reading again", disabled: isRetrying) {
                            guard !isRetrying else { return }
                            isRetrying = true
                            Task {
                                defer { isRetrying = false }
                                await appModel.refreshChatFace(.session(sessionID))
                            }
                        }
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                }
                if case .ready? = state, knownEmpty == true, appModel.chatSpoken[sessionID] == nil {
                    emptyRoom
                } else {
                    document
                        .overlay(alignment: .top) {
                            if case .waiting(let on)? = state { ChatWaitingLine(text: "Waiting on " + on + "…") }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(FaceObservation(demand: sessionID.isEmpty ? nil : .key(.conversation(session: sessionID))))
    }

    private var document: some View {
        TranscriptDocumentView(sessionID: sessionID, bottomInset: clearance.clearance(), handle: handle)
            .ignoresSafeArea(.container, edges: .bottom)
            .environment(\.transcriptOpenSettings) { [inlineCards] in inlineCards.openPage(.settings) }
    }

    private var emptyRoom: some View {
        GeometryReader { geometry in
            ScrollView {
                let readiness = appModel.providerReadiness
                VStack(spacing: 0) {
                    switch readiness {
                    case .loading: ShellLoadingState(text: "Checking providers…")
                    case .unavailable(let reason): NativeEmptyState(title: "Providers unavailable", detail: reason)
                    case .needsConnection: EmptyView()
                    case .needsChatModel:
                        NativeEmptyState(title: "Choose a Chat model", detail: "An account is connected. Chat begins once its model is chosen.",
                                         action: ShellStateAction(title: "Open Providers") { inlineCards.openPage(.providers) })
                    case .ready, .retainedModel:
                        ShellEmptyRoom(personaName: appModel.agentDisplayName) { suggestion in
                            ChatEmptyStateSuggestionAction.apply(suggestion, model: appModel, activeSessionID: sessionID)
                        }
                    }
                    if chatPageIsVisible {
                        ChatProviderConnectEmptyState(needsConnection: readiness == .needsConnection) { inlineCards.openPage(.providers) }
                            .id(sessionID)
                    }
                }
                .padding(.bottom, NativeAgentSpacing.xl)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .bottom)
            }
        }
        .padding(.horizontal, NativeAgentShellLayout.roomGutter)
        .frame(maxWidth: NativeAgentShellLayout.roomColumn)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

struct ChatRestoreIssueState: View {
    let issue: String
    @Environment(AppModel.self) private var appModel
    @State private var isRetrying = false

    var body: some View {
        NativeEmptyState(
            title: "I couldn't open a conversation",
            detail: issue,
            action: ShellStateAction(title: isRetrying ? "Opening conversation…" : "Try opening again", disabled: isRetrying) {
                guard !isRetrying else { return }
                isRetrying = true
                Task {
                    defer { isRetrying = false }
                    await appModel.loadChatState()
                }
            }
        )
        .textSelection(.enabled)
    }
}
