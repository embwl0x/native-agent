import Foundation
import SwiftUI
import NativeAgentShared
import AppKit
import UniformTypeIdentifiers
// Blueprint: | `DetachedChatPanelView.swift` | `DetachedChatPanelView`: session transcript/composer through shared owners |



struct DetachedChatPanelView: View {
    let sessionId: String
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hudInk) private var hud

    @State private var didInitialLoad = false
    @State private var transcriptHandle = TranscriptDocumentHandle()
    @State private var composerClearance = ChatComposerClearance()
    @State private var composerCards = ComposerShellState()
    private var inlineCards: CardControls { CardControls.shared }
    @State private var isCapturing = false
    @State private var isRetryingLoad = false
    @State private var toasts = ChatToastQueue()
    @State private var voiceInput = FaceVoiceInput()
    @State private var voiceDraftBeforeListening = ""
    @State private var voiceDraftRevision: UInt64 = 0
    @State private var voiceGeneration = 0
    @State private var voiceAcceptsTranscript = false
    @FocusState private var inputFocused: Bool
    private var isSubmittingSend: Bool { appModel.chatSubmittingSessions.contains(sessionId) }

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
                    .padding(.horizontal, NativeAgentSpacing.md)
            }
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
        .observeDictation(voiceInput, showToast: showToast)
        .onChange(of: sessionTitle, initial: true) { _, title in
            guard let title else { return }
            DetachedChatWindowController.shared.updateTitle(
                sessionId: sessionId,
                title: title
            )
        }
        .inlineCardSetup(inlineCards, sessionID: sessionId)
        .onDisappear {
            endPanelDictation()
        }
        .focusedSceneValue(\.chatCommandActions, ChatFocusedCommandActions(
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
            switch conversationState {
            case .ready?:
                if knownEmpty == true { emptyState.frame(maxWidth: .infinity, maxHeight: .infinity) }
                else { document }
            case .unavailable(let failure)?:
                VStack(spacing: 0) {
                    NativeEmptyState(
                        title: ChatShellCopy.unreadableTitle,
                        detail: failure.localizedDescription,
                        action: ShellStateAction(title: isRetryingLoad ? "Reading conversation…" : "Try reading again", disabled: isRetryingLoad) {
                            retryDetachedHistoryLoad()
                        }
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    document
                }
            case .waiting(let on)?: document.overlay(alignment: .top) { ChatWaitingLine(text: "Waiting on " + on + "…") }
            case nil: document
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
        let shownTurn = appModel.turnFace(for: sessionId)?.turnID
        return VStack(spacing: NativeAgentSpacing.sm) {
            VStack(spacing: 0) { MacChatOtherSessionsBanner(sessionID: sessionId) }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [composerClearance] height in
                    composerClearance.above = hud && height > 0 ? height + NativeAgentSpacing.sm : 0
                }
            VStack(spacing: 0) {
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
                        .padding(.bottom, NativeAgentSpacing.sm)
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
                            .padding(.bottom, NativeAgentSpacing.sm)
                            .transition(NativeAgentMotion.fade)
                    }
                }
                .animation(
                    Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion),
                    value: toasts.current
                )

                DetachedChatComposer(
                    showsSettings: hud,
                    draft: panelDraft,
                    sessionId: sessionId,
                    placeholder: ChatShellCopy.composerPlaceholder,
                    voiceInput: voiceInput,
                    screenCaptureAllowed: screenCaptureAllowed,
                    screenCaptureDisabled: !sessionIsAvailable || isBusy || isCapturing || !screenCaptureAllowed,
                    pendingAttachmentCount: pendingAttachments.count,
                    isRunning: isBusy,
                    sendAllowed: sessionIsAvailable && !isCapturing && !appModel.providerSavingChatBrain,
                    inputFocused: $inputFocused,
                    onToggleVoice: toggleVoice,
                    onDiscardVoice: discardPanelDictation,
                    onCaptureScreen: captureScreen,
                    onAttach: pickFileToAttach,
                    onDrop: handleDrop,
                    onStop: { appModel.stopTurn(shownTurn, in: sessionId) },
                    onSend: send,
                    onTranscript: { newVal in
                        guard voiceAcceptsTranscript else { return }
                        if ChatTranscriptPresentation.hasVisibleText(newVal) {
                            panelDraft.dictate(composeVoiceDraft(newVal), revision: voiceDraftRevision)
                        }
                    },
                    onRestingHeight: hud ? { [composerClearance] height in
                        composerClearance.measuredComposerHeight = height + NativeAgentSpacing.md
                    } : nil
                )
            }
        }
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.vertical, NativeAgentSpacing.md)
    }

    private func send() {
        if voiceAcceptsTranscript {
            Task { @MainActor in if await finishPanelDictation() { send() } }
            return
        }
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
        endPanelDictation()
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

    private func endPanelDictation() {
        voiceGeneration &+= 1
        voiceAcceptsTranscript = false
        voiceDraftBeforeListening = ""
        voiceInput.discardListening()
    }

    private func discardPanelDictation() {
        if voiceAcceptsTranscript, panelDraft.manualEditRevision == voiceDraftRevision {
            panelDraft.edit(voiceDraftBeforeListening)
        }
        endPanelDictation()
    }

    private func toggleVoice() {
        if voiceInput.isStarting { discardPanelDictation(); return }
        if voiceInput.isListening {
            Task { @MainActor in _ = await finishPanelDictation() }
        } else {
            let requestedGeneration = voiceGeneration
            Task {
                guard requestedGeneration == voiceGeneration else { return }
                if voiceAcceptsTranscript {
                    guard await finishPanelDictation() else { return }
                }
                let startGeneration = voiceGeneration
                let listening = await ChatAttachmentTypeResolver.beginDictation(
                    voiceInput, client: appModel.client, draft: panelDraft,
                    isCurrent: { startGeneration == voiceGeneration },
                    prepareDraft: { base, revision in
                        voiceDraftBeforeListening = base
                        voiceDraftRevision = revision
                    },
                    showToast: showToast
                )
                if startGeneration == voiceGeneration { voiceAcceptsTranscript = listening }
            }
        }
    }

    private func finishPanelDictation() async -> Bool {
        let stoppedGeneration = voiceGeneration
        return await ChatAttachmentTypeResolver.finishDictation(
            voiceInput, draft: panelDraft, revision: voiceDraftRevision,
            isCurrent: { stoppedGeneration == voiceGeneration },
            base: { voiceDraftBeforeListening }, finished: {
            voiceAcceptsTranscript = false
            voiceDraftBeforeListening = ""
            voiceGeneration &+= 1
        }, attach: { pendingAttachments.append($0) }, showToast: showToast)
    }

    private func captureScreen() {
        if voiceAcceptsTranscript {
            Task { @MainActor in if await finishPanelDictation() { captureScreen() } }
            return
        }
        guard !isCapturing else { return }
        guard appModel.beginChatSubmission(sessionId) else { return }
        let captured = appModel.readFaceComposer(session: sessionId)
        isCapturing = true
        showToast("Capturing screen...")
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
                transcriptHandle.goToLatest()
                if appModel.clearFaceAcceptedComposer(.init(captured)).disposition == .applied {
                    endPanelDictation()
                }
            }, showToast: showToast)
        }
    }

    private func composeVoiceDraft(_ transcript: String) -> String {
        ChatAttachmentTypeResolver.voiceDraft(base: voiceDraftBeforeListening, transcript: transcript)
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
        TranscriptDocumentView(sessionID: sessionId, wholeHistory: true,
                               bottomInset: hud ? clearance.clearance() : 0, handle: handle)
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
    let onTranscript: (String) -> Void
    let onRestingHeight: ((CGFloat) -> Void)?
    @State private var stripHeight: CGFloat = 0
    @State private var fieldHeight: CGFloat = 0
    @State private var oneLine: CGFloat = 0

    private var restingHeight: CGFloat? {
        guard onRestingHeight != nil, stripHeight > 0, fieldHeight > 0, oneLine > 0 else { return nil }
        return (stripHeight - fieldHeight + oneLine).rounded()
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
                voiceInput.isListening ? "" : placeholder,
                text: draft.textBinding,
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
            .onChange(of: voiceInput.transcript) { _, newVal in onTranscript(newVal) }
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
    }
}
