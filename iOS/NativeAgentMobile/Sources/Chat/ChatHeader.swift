import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `ChatHeader.swift` | The conversation's own header: whose it is or what it is called, what the agent is doing in it, the way to everything else, and the chat's actions with the options sheet |

struct ChatHeader: View {
    let transcript: MobileTranscriptHandle
    private let store = ChatStore.shared
    private let sync = iCloudSyncEngine.shared
    @Environment(PairedMacClient.self) private var bridgeClient
    @State private var showsChoices = false

    var body: some View {
        let display = PhoneTurnActivity.shared.display(for: bridgeClient)
        let session = store.shownConversation ?? ""
        let operation = ChatSample.isOn ? nil : display.operation
        let isWorking = display.working || ChatSample.isStreaming
        HStack(alignment: .top, spacing: NativeAgentSpacing.sm) {
            if !PhoneRoom.shared.showsDrawerColumn {
                Button { PhoneRoom.shared.slideDrawer(open: true) } label: {
                    AliveTitleControlLabel(systemImage: "line.3.horizontal")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Everything here")
                .accessibilityHint("The table, recent things, conversations and \(sync.agentDisplayName)")
            }
            AlivePageHeader(title: title, line: ChatSample.isStreaming ? "Working on it" : display.line,
                            dot: !ChatSample.isOn && !bridgeClient.connection.holds ? .away : isWorking ? .working : .here, style: .root,
                            showsStatus: !ChatSample.isOn) {
                ChatActionsMenu(transcript: transcript, showsChoices: $showsChoices)
            }
        }
        .aliveTabHeaderInsets()
        .onChange(of: operation, initial: true) { _, operation in
            transcript.shownOperation = operation.map { (session, $0) }
        }
        .task(id: display.expires) { await PhoneTurnActivity.shared.refreshDisplay(at: display.expires) }
        .sheet(isPresented: $showsChoices, onDismiss: { transcript.controller?.visibilityChanged() }) {
            NavigationStack {
                AlivePage(title: "Chat options") { ChatChoices() }
                    .toolbar { Button("Done") { showsChoices = false } }
                    .aliveTint()
            }
            .presentationDetents([.medium, .large])
        }
        #if DEBUG
        .task { if ChatSample.wants("-chatSampleModel") { showsChoices = true } }
        #endif
    }

    private var title: String {
        guard let shown = store.shownConversation, let main = store.mainConversation, shown != main else { return sync.agentDisplayName }
        return sync.sessions.first { $0.id == shown }?.displayTitle.trimmedNonEmpty ?? sync.agentDisplayName
    }
}

private struct ChatActionsMenu: View {
    private let store = ChatStore.shared
    @Environment(PairedMacClient.self) private var bridgeClient
    @Environment(VoiceOutputController.self) private var voiceOutput
    let transcript: MobileTranscriptHandle
    @Binding var showsChoices: Bool

    var body: some View {
        Menu {
            replyActions
            Button {
                store.startNewSession()
            } label: {
                Label("New chat", systemImage: "square.and.pencil")
            }
            .disabled(store.isSwitchingSession)

            if let target = store.regenerationTarget {
                Button {
                    store.regenerate(target.id, in: target.sessionID, client: bridgeClient, controls: .phone) { transcript.goToLatest() }
                } label: {
                    Label("Answer again", systemImage: "arrow.clockwise")
                }
                .accessibilityHint("Asks the agent to answer the same question again")
            }

            Toggle(isOn: Binding(
                get: { voiceOutput.enabled },
                set: { voiceOutput.setEnabled($0) }
            )) {
                Label("Speak chat replies", systemImage: "speaker.wave.2")
            }
            .accessibilityLabel(voiceOutput.enabled ? "Disable spoken chat replies" : "Enable spoken chat replies")

            Divider()

            Button {
                showsChoices = true
            } label: {
                Label("Chat options", systemImage: "slider.horizontal.3")
            }
            .accessibilityLabel("Chat options: provider, model and processing")
        } label: {
            AliveTitleControlLabel(systemImage: "ellipsis")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Chat actions")
        .accessibilityActions { replyActions }
        .accessibilityHint("Reply actions, new chat, spoken replies and chat options")
    }

    @ViewBuilder private var replyActions: some View {
        let reply = store.shownMessages.last { $0.role == .assistant && $0.matter == nil }
        let session = store.shownConversation
        if voiceOutput.isSpeaking {
            Button("Stop reading", systemImage: "speaker.slash") { voiceOutput.stop() }
        }
        if let session, let reply, reply.savedID != nil, !reply.isStreaming, reply.text.trimmedNonEmpty != nil {
            if voiceOutput.canOfferReading && !voiceOutput.isSpeaking {
                Button("Read last reply aloud", systemImage: "speaker.wave.2") {
                    guard session == store.shownConversation, store.shownMessages.contains(reply) else { return }
                    voiceOutput.speak(reply, requested: true)
                }
                if voiceOutput.canContinue(reply) {
                    Button("Continue reading", systemImage: "play") {
                        guard session == store.shownConversation, store.shownMessages.contains(reply) else { return }
                        voiceOutput.speak(reply, requested: true, continuing: true)
                    }
                }
            }
            Button("Copy last reply", systemImage: "doc.on.doc") {
                guard session == store.shownConversation, let controller = transcript.controller, controller.sessionKey == session,
                      store.shownMessages.contains(reply) else { return }
                controller.copyMessage(reply.id.uuidString)
            }
        }
    }
}
