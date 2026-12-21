import Foundation
import SwiftUI
import NativeAgentShared
import AppKit
import UniformTypeIdentifiers
// Blueprint: | `DetachedChatPanelView.swift` | `DetachedChatPanelView`: the session's composer, its window's transcript handle and its Latest |



struct DetachedChatPanelView: View {
    let sessionId: String
    let transcriptHandle: TranscriptDocumentHandle
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hudInk) private var hud
    @Environment(\.chatStage) private var chatStage
    private var visible: Bool { chatStage.shown }

    @State private var didInitialLoad = false
    @State private var composerClearance = ChatComposerClearance()
    @State private var composerCards = ComposerShellState()
    private var inlineCards: CardControls { CardControls.shared }
    @State private var isCapturing = false
    @State private var isRetryingLoad = false
    @State private var toasts = ChatToastQueue()
    @State private var voiceOwner = UUID()
    @FocusState private var inputFocused: Bool
    @State private var composerHeld = false

    private var panelDraft: ChatComposerDraft { appModel.composerDraft(for: sessionId) }

    private var pendingAttachments: [FaceAttachment] {
        get { appModel.chatPendingAttachments[sessionId] ?? [] }
        nonmutating set { appModel.chatPendingAttachments[sessionId] = newValue }
    }

    private var conversationState: FaceReadState? {
        appModel.face.slot(.conversation(session: sessionId)).select("state", as: ConversationFace.self) { $0?.state }
    }

    private var knownEmpty: Bool? {
        let id = sessionId
        return appModel.face.slot(.sessions).select("empty:\(id)", as: SessionListFace.self) {
            guard let value = $0, value.allIDs.contains(id) else { return nil }
            return value.emptyIDs.contains(id)
        }
    }

    private var isBusy: Bool {
        appModel.turnPart("isBusy", for: sessionId) { $0?.isBusy == true }
    }

    private var screenCaptureAllowed: Bool {
        appModel.settingsScreenCaptureEnabled == true
    }

    private var sessionPresentation: DetachedChatSessionPresentation {
        let presentation = appModel.face.slot(.session(sessionId)).select("detachedSession", as: SessionRowFace.self) { row in
            row.map { $0.isPresent ? DetachedChatSessionPresentation.available(title: $0.title) : .unavailable }
        }
        if let presentation { return presentation }
        if let index = appModel.face.slot(.sessionNavigation).value(as: SessionNavigationFace.self),
           index.hasLoadedIndex, index.issue == nil,
           let sessions = appModel.face.slot(.sessions).value(as: SessionListFace.self),
           !sessions.allIDs.contains(sessionId) { return .unavailable }
        return .waiting
    }

    private var sessionIsAvailable: Bool {
        sessionPresentation.isAvailable
    }

    private var sessionTitle: String? {
        if case .available(let title) = sessionPresentation { return title }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            InboxStripContainer { notes in
                notes
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, NativeAgentSpacing.md)
            if hud {
                messageScrollback
                    .overlay(alignment: .bottom) { composer }
            } else {
                messageScrollback
                composer
            }
        }
        .frame(minWidth: hud ? nil : 380, minHeight: hud ? nil : 280)
        .modifier(ChatAttachmentDropTarget(isEnabled: sessionIsAvailable, onDrop: {
            handleDrop($0)
            return true
        }))
        .background {
            if !hud { ShellSheet().overlay { WindowHaze(sessionId: sessionId) } }
        }
        .preferredColorScheme(hud ? .dark : AppearanceController.shared.colorScheme)
        .task(id: sessionId) {
            guard !didInitialLoad else { return }
            didInitialLoad = true
            await appModel.loadDetachedSessionMessages(sessionId)
            inputFocused = true
        }
        .modifier(FaceObservation(demand: .key(.conversation(session: sessionId))))
        .observeDictation(panelDraft, owner: voiceOwner, showToast: showToast)
        .onChange(of: sessionTitle, initial: true) { _, title in
            guard let title else { return }
            DetachedChatWindowController.shared.updateTitle(
                sessionId: sessionId,
                title: title
            )
        }
        .inlineCardSetup(inlineCards, sessionID: sessionId)
        .onDisappear {
            panelDraft.endDictation(owner: voiceOwner)
        }
        .onChange(of: inputFocused) { _, focused in if visible { composerHeld = focused } }
        .onChange(of: visible) { _, now in
            if !now { inputFocused = false; panelDraft.endDictation(owner: voiceOwner) } else if composerHeld { inputFocused = true }
        }
        .focusedSceneValue(\.chatCommandActions, !visible ? nil : ChatFocusedCommandActions(
            send: send,
            attach: pickFileToAttach,
            toggleVoice: toggleVoice,
            focusComposer: { inputFocused = true },
            focusTranscriptSearch: { transcriptHandle.showFind() },
            findNext: { transcriptHandle.findNext() },
            findPrevious: { transcriptHandle.findPrevious() }
        ))
    }


    @ViewBuilder
    private var messageScrollback: some View {
        if !sessionIsAvailable {
            detachedSessionUnavailableState.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let state = conversationState
            if case .ready? = state, knownEmpty == true, appModel.chatSpoken[sessionId] == nil {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if case .unavailable(let failure)? = state {
                        NativeEmptyState(
                            title: ChatShellCopy.unreadableTitle,
                            detail: failure.localizedDescription,
                            action: ShellStateAction(title: isRetryingLoad ? "Reading conversation…" : "Try reading again", disabled: isRetryingLoad) {
                                retryDetachedHistoryLoad()
                            }
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    }
                    document.overlay(alignment: .top) {
                        if case .waiting(let on)? = state { ChatWaitingLine(text: "Waiting on " + on + "…") }
                    }
                }
            }
        }
    }

    private var document: some View {
        DetachedTranscriptDocument(
            sessionId: sessionId,
            clearance: composerClearance,
            handle: transcriptHandle,
            openSettings: { [inlineCards] in inlineCards.openPage(.settings) }
        )
        .overlay(alignment: .bottom) {
            if visible {
                ChatLatestPillGate(handle: transcriptHandle, animation: Animation.respecting(NativeAgentMotion.spring, reduceMotion: reduceMotion)) {
                    ChatLatestPill(sessionID: sessionId) { transcriptHandle.goToLatest() }
                        .padding(.bottom, hud ? composerClearance.clearance(floor: NativeAgentSpacing.lg) + composerClearance.growth
                                 : NativeAgentSpacing.lg)
                        .frame(maxWidth: .infinity, alignment: .bottom)
                        .transition(NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottom))
                }
            }
        }
    }

    private var composer: some View {
        HouseGlassContainer(spacing: 0) {
            inputBar
                .environment(composerCards)
                .disabled(!sessionIsAvailable)
        }
    }

    private func retryDetachedHistoryLoad() {
        guard !isRetryingLoad else { return }
        isRetryingLoad = true
        Task { @MainActor in
            await appModel.loadDetachedSessionMessages(sessionId)
            isRetryingLoad = false
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !hud, case let .available(title) = sessionPresentation {
            NativeEmptyState(
                title: "Detached conversation",
                detail: "Messages you send here go to “\(title)”. This window stays open until you close it."
            )
        }
    }

    @ViewBuilder
    private var detachedSessionUnavailableState: some View {
        Group {
            if sessionPresentation == .waiting {
                NativeEmptyState(title: "Waiting on this conversation…", detail: "Close this window to cancel waiting.")
            } else {
                NativeEmptyState(title: DetachedChatSessionPresentation.unavailableTitle,
                                 detail: DetachedChatSessionPresentation.unavailableDetail)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            sessionPresentation == .waiting ? "Waiting on this conversation. Close this window to cancel waiting."
                : DetachedChatSessionPresentation.unavailableTitle + ". " + DetachedChatSessionPresentation.unavailableDetail
        )
    }


    private var inputBar: some View {
        let shownTurn = appModel.turnPart("turnID", for: sessionId) { $0?.turnID }
        return VStack(spacing: NativeAgentSpacing.sm) {
            VStack(spacing: 0) {
                MacChatOtherSessionsBanner(sessionID: sessionId)
                VStack(spacing: 0) {
                    if !pendingAttachments.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: NativeAgentSpacing.sm) {
                                ForEach(pendingAttachments, id: \.id) { att in
                                    AttachmentChip(attachment: att, failure: appModel.chatAttachmentFailures[att.id]) {
                                        pendingAttachments.removeAll { $0.id == att.id }
                                    }
                                }
                            }
                            .padding(.horizontal, NativeAgentSpacing.xs)
                        }
                        if let line = ChatComposerTray.countLine(pendingAttachments.count) {
                            Text(line)
                                .font(ShellType.caption)
                                .foregroundStyle(ShellInk.quiet)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, NativeAgentSpacing.md)
                        }
                    }
                }
                .animation(
                    Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion),
                    value: pendingAttachments.count
                )

                ZStack {
                    if let toast = toasts.current {
                        NoticePill(text: toast)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(NativeAgentMotion.fade)
                    }
                }
                .animation(
                    Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion),
                    value: toasts.current
                )
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [composerClearance] height in
                composerClearance.above = hud && height > 0 ? height + NativeAgentSpacing.sm : 0
            }
            VStack(spacing: 0) {
                DetachedChatComposer(
                    showsSettings: hud,
                    draft: panelDraft,
                    sessionId: sessionId,
                    placeholder: ChatShellCopy.composerPlaceholder,
                    voiceInput: panelDraft.voiceInput,
                    screenCaptureAllowed: screenCaptureAllowed,
                    screenCaptureDisabled: !sessionIsAvailable || isBusy || isCapturing || !screenCaptureAllowed,
                    pendingAttachmentCount: pendingAttachments.count,
                    isRunning: isBusy,
                    sendAllowed: sessionIsAvailable && !isCapturing && !appModel.providerSavingChatBrain,
                    inputFocused: $inputFocused,
                    onToggleVoice: toggleVoice,
                    onDiscardVoice: { panelDraft.endDictation(discard: true) },
                    onCaptureScreen: captureScreen,
                    onAttach: pickFileToAttach,
                    onDrop: handleDrop,
                    onStop: { appModel.stopTurn(shownTurn, in: sessionId) },
                    onSend: send,
                    onRestingHeight: hud ? { [composerClearance] height in
                        composerClearance.measuredComposerHeight = height + NativeAgentSpacing.md
                    } : nil,
                    onGrowth: hud ? { [composerClearance] growth in composerClearance.growth = growth } : nil
                )
            }
        }
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.vertical, NativeAgentSpacing.md)
    }

    private func send() {
        if panelDraft.settleDictation(owner: voiceOwner, model: appModel, toast: showToast, then: send) { return }
        let submitted = appModel.readFaceComposer(session: sessionId)
        let text = submitted.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isCapturing, (!text.isEmpty || !submitted.attachments.isEmpty) else { return }
        switch ChatSlashCommandRouting.decide(text: text, supportsDispatch: hud) {
        case .unsupportedHere(let command): showToast(ChatSlashCommandRouting.unsupportedMessage(command: command)); return
        case .unknownCommand(let command): showToast(ChatSlashCommandRouting.unknownMessage(command: command)); return
        case .sendAsMessage: break
        case .dispatch(let command): runSlashCommand(command, sent: submitted.text); return
        }
        appModel.sendComposer(submitted, text: text) { showToast($0) }
        transcriptHandle.goToLatest()
    }

    private func runSlashCommand(_ command: String, sent: String) {
        let name = String(command.prefix { !$0.isWhitespace }).lowercased()
        guard let route = ChatSlashCommandRegistry.descriptor(named: name)?.route, AppModel.slashMutations.contains(route) else {
            showToast(ChatSlashCommandRouting.unsupportedMessage(command: name))
            return
        }
        let argument = String(command.drop { !$0.isWhitespace }.drop { $0.isWhitespace })
        let editedAt = panelDraft.editedAt
        guard appModel.beginChatSubmission(sessionId) else { return }
        Task { @MainActor in
            defer { appModel.endChatSubmission(sessionId) }
            await appModel.performSlashMutation(route, argument: argument, session: sessionId, sent: sent, editedAt: editedAt) { showToast($0) }
        }
    }

    private func toggleVoice() {
        panelDraft.toggleVoice(owner: voiceOwner, model: appModel, toast: showToast)
    }

    private func captureScreen() {
        if panelDraft.settleDictation(owner: voiceOwner, model: appModel, toast: showToast, then: captureScreen) { return }
        guard !isCapturing else { return }
        guard appModel.beginChatSubmission(sessionId) else { return }
        let captured = appModel.readFaceComposer(session: sessionId)
        isCapturing = true
        showToast("Capturing screen…")
        Task {
            defer {
                isCapturing = false
                appModel.endChatSubmission(sessionId)
            }
            await ChatAttachmentTypeResolver.sendScreenshot(captured, client: appModel.client, canSubmit: {
                true
            }, submit: { prompt, attachments in
                await appModel.startChatTurnForSession(prompt, attachments: attachments, sessionId: sessionId)
            }, accepted: { acceptedSessionId in
                guard acceptedSessionId == sessionId else { return }
                if transcriptHandle.controller?.sessionID == sessionId { transcriptHandle.goToLatest() }
                _ = appModel.clearFaceAcceptedComposer(.init(captured))
            }, showToast: showToast)
        }
    }

    private func pickFileToAttach() {
        ChatAttachmentTypeResolver.pickFileToAttach(
            attachFile: attachLocalFile,
            showToast: showToast
        )
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        ChatAttachmentTypeResolver.attachProviders(providers, appModel: appModel, sessionId: sessionId, showToast: showToast)
    }

    private func attachLocalFile(_ url: URL) {
        ChatAttachmentTypeResolver.attachLocalFile(url, to: appModel, sessionId: sessionId, showToast: showToast)
    }

    private func showToast(_ message: String) {
        toasts.show(message)
    }

}

private struct DetachedTranscriptDocument: View {
    let sessionId: String
    let clearance: ChatComposerClearance
    let handle: TranscriptDocumentHandle
    let openSettings: @Sendable @MainActor () -> Void
    @Environment(\.hudInk) private var hud

    var body: some View {
        TranscriptDocumentView(sessionID: sessionId, bottomInset: hud ? clearance.clearance() : 0,
                               floatingLift: hud ? clearance.growth : 0, handle: handle)
            .environment(\.transcriptOpenSettings, openSettings)
    }
}

enum DetachedChatSessionPresentation: Equatable {
    case available(title: String)
    case waiting
    case unavailable

    static let unavailableTitle = "This conversation is no longer here"
    static let unavailableDetail = "I can't take messages from this window. Close it and choose another conversation in the main window."

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

private struct DetachedChatComposer: View {
    let showsSettings: Bool
    let draft: ChatComposerDraft
    let sessionId: String
    let placeholder: String
    let voiceInput: FaceVoiceInput
    let screenCaptureAllowed: Bool
    let screenCaptureDisabled: Bool
    let pendingAttachmentCount: Int
    let isRunning: Bool
    let sendAllowed: Bool
    @FocusState.Binding var inputFocused: Bool
    let onToggleVoice: () -> Void
    let onDiscardVoice: () -> Void
    let onCaptureScreen: () -> Void
    let onAttach: () -> Void
    let onDrop: ([NSItemProvider]) -> Void
    let onStop: () -> Void
    let onSend: () -> Void
    let onRestingHeight: ((CGFloat) -> Void)?
    let onGrowth: ((CGFloat) -> Void)?
    @Environment(\.hudInk) private var hud
    @State private var stripHeight: CGFloat = 0
    @State private var fieldHeight: CGFloat = 0
    @State private var oneLine: CGFloat = 0

    private var restingHeight: CGFloat? {
        guard onRestingHeight != nil, stripHeight > 0, fieldHeight > 0, oneLine > 0 else { return nil }
        return (stripHeight - fieldHeight + oneLine).rounded()
    }

    private var growth: CGFloat {
        guard onGrowth != nil, fieldHeight > 0, oneLine > 0 else { return 0 }
        return max(0, fieldHeight - oneLine).rounded()
    }

    var body: some View {
        MacChatComposerControlStrip(
            isListening: voiceInput.isListening || voiceInput.isStarting,
            isStopping: voiceInput.isStopping,
            screenCaptureAllowed: screenCaptureAllowed,
            screenCaptureDisabled: screenCaptureDisabled,
            pendingAttachmentCount: pendingAttachmentCount,
            isRunning: isRunning,
            canSend: { sendAllowed && (draft.hasVisibleText || pendingAttachmentCount > 0) },
            onToggleVoice: onToggleVoice,
            onDiscardVoice: onDiscardVoice,
            onCaptureScreen: onCaptureScreen,
            onAttach: onAttach,
            onStop: onStop,
            onSend: onSend,
            onFocusRequest: { inputFocused = true },
            isFocused: inputFocused,
            sessionId: sessionId,
            showsConversationSettings: showsSettings
        ) {
            TextField(
                voiceInput.isListening && !hud ? "" : placeholder,
                text: draft.textBinding,
                prompt: hud ? Text(voiceInput.isListening ? "" : placeholder).foregroundStyle(Color.white.opacity(HUDGlass.secondaryInk)) : nil,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .transcriptFont()
            .accessibilityIdentifier(FaceComposerFocus.identifier(session: sessionId))
            .lineLimit(1...5)
            .fixedSize(horizontal: false, vertical: true)
            .focused($inputFocused)
            .shellComposerKeyboardTarget(
                isFocused: inputFocused,
                focus: { inputFocused = true },
                onPaste: onDrop
            )
            .foregroundStyle(voiceInput.isListening ? .secondary : .primary)
            .italic(voiceInput.isListening)
            .onSubmit(onSend)
            .onPasteCommand(of: [.fileURL, .image], perform: onDrop)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if height > 0 { fieldHeight = height }
            }
            .background(alignment: .topLeading) {
                Text(verbatim: placeholder)
                    .transcriptFont()
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if height > 0 { oneLine = height }
                    }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { stripHeight = $0 }
        .onChange(of: restingHeight, initial: true) { _, height in
            if let height { onRestingHeight?(height) }
        }
        .onChange(of: growth, initial: true) { _, growth in onGrowth?(growth) }
    }
}
