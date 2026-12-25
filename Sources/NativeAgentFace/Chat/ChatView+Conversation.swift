import SwiftUI
import AppKit
import NativeAgentShared
// Blueprint: | `ChatView+Conversation.swift` | Conversation column, its header and composer dock |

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
                            composerCardState: composerCardState,
                            composerClearance: composerClearance,
                            inputFocused: $inputFocused,
                            acts: ChatComposerActs(
                                toggleVoice: toggleVoice, captureScreen: captureScreen, attach: pickFileToAttach,
                                send: send, suggestsCommands: true, goTo: { transcriptHandle.goTo($0) }
                            )
                        )
                    }
                }
            }
                .onChange(of: transcriptLatestRequest) { _, _ in
                    guard chatPageIsVisible else { return }
                    transcriptHandle.goToLatest()
                }
                .liveTask {
                    let ahead = !appModel.client.isConnected
                    await appModel.loadChatState()
                    if !ahead { transcriptLatestRequest &+= 1 }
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
                appModel.clearChatMessages(in: sessionId)
            }
            Button("Cancel", role: .cancel) {
                clearConfirmation.cancel()
            }
        }
        .contentShape(Rectangle())
        .chatCommands(chatPageIsVisible ? ChatFocusedCommandActions(
            send: { if chatPageIsVisible { send() } },
            stop: appModel.shownStop(in: appModel.activeChatSessionId),
            attach: { if chatPageIsVisible { pickFileToAttach() } },
            toggleVoice: { if chatPageIsVisible { toggleVoice() } },
            focusComposer: { if chatPageIsVisible { inputFocused = true } },
            session: appModel.activeChatSessionId,
            transcript: transcriptHandle
        ) : nil)
    }

    private var chatRoom: some View {
        ChatTranscriptRoom(sessionID: appModel.activeChatSessionId, clearance: composerClearance, rooms: transcriptRooms)
    }
}

struct ChatRoomHeaderView: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.layoutProfile) private var layoutProfile

    private var inSimple: Bool { layoutProfile == SimpleViewMode.simple }

    private var shellConversationRead: ChatShellStatus.ConversationRead {
        let session = appModel.activeChatSessionId
        if appModel.chatPlaces[session]?.refusal != nil { return .unavailable }
        if appModel.conversationIsEmpty(session) { return .ready }
        return appModel.face.slot(.conversation(session: session)).select("shellStatus", as: ConversationFace.self) { face in
            guard let face else { return .missing }
            switch face.state {
            case .waiting(let on): return .waiting(on)
            case .unavailable: return .unavailable
            case .ready:
                return face.trouble ? .trouble : .ready
            }
        }
    }

    private var chatContactName: String? {
        appModel.face.slot(.conversation(session: appModel.activeChatSessionId))
            .select("contactName", as: ConversationFace.self) { $0?.contactName }
    }

    var body: some View {
        VStack(spacing: 0) {
            ShellRoomHeader(
                name: chatContactName ?? appModel.agentDisplayName,
                status: .make(conversation: shellConversationRead),
                onNewChat: inSimple
                    ? { appModel.startConversation() }
                    : nil,
                work: inSimple ? nil : WorkPaneHeaderButton()
            )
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
    let composerCardState: ComposerShellState
    let composerClearance: ChatComposerClearance
    @FocusState.Binding var inputFocused: Bool
    let acts: ChatComposerActs

    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }

    var body: some View {
        let activeSessionId = appModel.activeChatSessionId
        let draft = appModel.composerDraft(for: activeSessionId)
        HouseGlassContainer(spacing: ChatComposerTray.gap * 2) {
            VStack(spacing: 0) {
                UnsentSpeechStrip(sessionId: activeSessionId)
                ChatComposerInput(
                    draft: draft, session: activeSessionId, isActive: chatPageIsVisible,
                    inputFocused: $inputFocused, acts: acts, onGoTo: { appModel.openConversation($0) }
                )
                .environment(composerCardState)
            }
        }
        .faceInput()
        .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .topLeading)
        .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
        .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
        .frame(maxWidth: .infinity, alignment: NativeAgentShellLayout.roomAlignment)
        .onGeometryChange(for: CGFloat?.self) { [chatPageIsVisible] in
            chatPageIsVisible ? $0.size.height : nil
        } action: { height in
            if let height { composerClearance.measuredComposerHeight = height }
        }
    }
}
