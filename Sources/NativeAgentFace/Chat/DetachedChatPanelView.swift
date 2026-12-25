import Foundation
import SwiftUI
import NativeAgentShared
import AppKit
import UniformTypeIdentifiers
// Blueprint: | `DetachedChatPanelView.swift` | `DetachedChatPanelView`: the session's composer, its window's transcript handle, its Latest and, outside the HUD, whose card says it, the sign of what waits; another conversation is taken up in place, the view and its composer kept |



struct DetachedChatPanelView: View {
    let sessionId: String
    let transcriptHandle: TranscriptDocumentHandle
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hudInk) private var hud
    @Environment(\.chatStage) private var chatStage
    private var visible: Bool { chatStage.shown }
    private var finding: Bool { transcriptHandle.find.isOpen }

    @State private var loadedSession: String?
    @State private var composerClearance = ChatComposerClearance()
    @State private var composerCards = ComposerShellState()
    private var inlineCards: CardControls { CardControls.shared }
    @State private var voiceOwner = UUID()
    @FocusState private var inputFocused: Bool

    private var panelDraft: ChatComposerDraft { appModel.composerDraft(for: sessionId) }

    private var sessionPresentation: DetachedChatSessionPresentation {
        if let titled = appModel.chatTitle(sessionId) { return titled }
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
            if hud {
                Color.clear.frame(height: HUDController.shared.chatDrawn != .full ? NativeAgentSpacing.md : 0).accessibilityHidden(true)
                messageScrollback
                    .onGeometryChange(for: HUDChatTop.self, of: { [drawn = HUDController.shared.chatDrawn] in
                        HUDChatTop(size: drawn, y: $0.frame(in: .named(HUDGlass.space)).minY)
                    }) { HUDController.shared.chatTop = HUDChatTop(size: $0.size, y: $0.y - HUDPanel.margin) }
                    .overlay(alignment: .bottom) {
                        composer.onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { HUDController.shared.chatComposer = $0 }
                    }
            } else {
                WaitingCapsule()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .opacity(finding ? 0 : 1)
                    .animation(Animation.respecting(NativeAgentMotion.crossfade, reduceMotion: reduceMotion), value: finding)
                    .allowsHitTesting(!finding)
                    .accessibilityHidden(finding)
                messageScrollback
                composer
            }
        }
        .transcriptFind(transcriptHandle.find)
        .environment(\.layoutDirection, TranscriptDirection.layout)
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
            guard loadedSession != sessionId else { return }
            loadedSession = sessionId
            if !hud { inputFocused = true }
        }
        .modifier(FaceObservation(demand: appModel.conversationDemand(sessionId)))
        .observeDictation(panelDraft, owner: voiceOwner)
        .onChange(of: sessionTitle, initial: true) { _, title in
            guard let title else { return }
            DetachedChatWindowController.shared.updateTitle(
                sessionId: sessionId,
                title: title
            )
        }
        .inlineCardSetup(inlineCards, sessionID: sessionId)
        .onChange(of: sessionId, initial: true) { previous, now in
            guard previous != now else { return }
            composerCards.dismiss()
            appModel.chatComposerDrafts[previous]?.endDictation(owner: voiceOwner)
        }
        .onDisappear {
            panelDraft.endDictation(owner: voiceOwner)
        }
        .task(id: hud && sessionIsAvailable && HUDController.shared.chatTyping) {
            guard hud, sessionIsAvailable, HUDController.shared.chatTyping else { return }
            inputFocused = true
            HUDController.shared.chatTyping = false
        }
        .onChange(of: visible) { _, now in
            if !now { inputFocused = false; panelDraft.endDictation(owner: voiceOwner) }
        }
        .chatCommands(!visible || !sessionIsAvailable ? nil : ChatFocusedCommandActions(
            send: send,
            stop: appModel.shownStop(in: sessionId),
            attach: pickFileToAttach,
            toggleVoice: toggleVoice,
            focusComposer: { inputFocused = true },
            session: sessionId,
            transcript: transcriptHandle
        ))
    }


    @ViewBuilder
    private var messageScrollback: some View {
        if !sessionIsAvailable {
            detachedSessionUnavailableState.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if appModel.conversationIsEmpty(sessionId) {
            emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            document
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
                        .transition(NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .bottom))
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
        ChatComposerInput(
            draft: panelDraft, session: sessionId, isActive: visible, showsSettings: hud, inputFocused: $inputFocused,
            acts: ChatComposerActs(toggleVoice: toggleVoice, captureScreen: captureScreen, attach: pickFileToAttach,
                                   send: send, goTo: { transcriptHandle.goTo($0) }),
            measured: hud ? { [composerClearance] resting, growth in
                composerClearance.measuredComposerHeight = resting
                composerClearance.growth = growth
            } : nil
        )
        .padding(.horizontal, NativeAgentSpacing.lg)
        .padding(.top, NativeAgentSpacing.md)
    }

    private func send() {
        let session = sessionId
        var command: (@MainActor (String) -> Void)?
        if hud { command = { runSlashCommand($0, in: session) } }
        let handle = transcriptHandle
        appModel.submitComposer(in: session, owner: voiceOwner, command: command, sent: {
            if handle.controller?.sessionID == session { handle.goToLatest() }
            if hud { HUDController.shared.sentWhatWasHanded() }
        })
    }

    private func runSlashCommand(_ command: String, in session: String) {
        let name = String(command.prefix { !$0.isWhitespace }).lowercased()
        guard let route = ChatSlashCommandRegistry.descriptor(named: name)?.route, AppModel.slashMutations.contains(route) else {
            panelDraft.hold(because: ChatSlashCommandRouting.unsupportedMessage(command: name))
            return
        }
        appModel.sendCommand(route, argument: String(command.drop { !$0.isWhitespace }.drop { $0.isWhitespace }), in: session)
    }

    private func toggleVoice() {
        panelDraft.toggleVoice(owner: voiceOwner, model: appModel)
    }

    private func captureScreen() {
        if panelDraft.settleDictation(owner: voiceOwner, then: captureScreen) { return }
        let session = sessionId
        appModel.showScreen(in: session, while: { [composerCards] in composerCards.session == $0 }) { [transcriptHandle] in
            if transcriptHandle.controller?.sessionID == session { transcriptHandle.goToLatest() }
        }
    }

    private func pickFileToAttach() {
        ChatAttachmentTypeResolver.pickFileToAttach(for: appModel, sessionId: sessionId)
    }

    private func handleDrop(_ providers: [NSItemProvider]) {
        ChatAttachmentTypeResolver.attachProviders(providers, appModel: appModel, sessionId: sessionId)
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
