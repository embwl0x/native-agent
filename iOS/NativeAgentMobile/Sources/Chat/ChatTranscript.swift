import NativeAgentShared
import SwiftUI
import UIKit
// Blueprint: | `ChatTranscript.swift` | The conversation itself, from the shelf's own copy before anything syncs: what the transcript draws, what its presses do, the words for when there is nothing yet, and Latest |

struct ChatTranscript: View {
    let transcript: MobileTranscriptHandle
    private let store = ChatStore.shared
    private let sync = iCloudSyncEngine.shared
    @Environment(PairedMacClient.self) private var bridgeClient
    @Environment(PairingStore.self) private var pairingStore
    @Environment(VoiceOutputController.self) private var voiceOutput
    @Environment(\.faceRouter) private var router
    @Environment(\.scenePhase) private var scene
    @State private var showsSetup = false

    var body: some View {
        let input = self.input
        Group {
            if input.isEmpty {
                ScrollView {
                    nothingYet
                        .containerRelativeFrame(.vertical)
                }
                .scrollDismissesKeyboard(.interactively)
                .contentShape(Rectangle())
                .onTapGesture {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil, from: nil, for: nil
                    )
                }
            } else {
                GeometryReader { geometry in
                    MobileTranscriptView(input: input, width: geometry.size.width, bottomInset: geometry.safeAreaInsets.bottom,
                                         actions: actions, handle: transcript)
                        .clipShape(TranscriptEnd(above: transcript.endsAtFoot ? geometry.safeAreaInsets.bottom - NativeAgentMobileTheme.Spacing.md : 0))
                        .ignoresSafeArea(edges: .bottom)
                        .overlay(alignment: .top) {
                            if let issue = transcript.issue { MobileTranscriptIssue(text: issue) }
                        }
                }
            }
        }
        .onChange(of: visibleConversation, initial: true) { _, visible in
            ChatStore.inFront = visible
            transcript.controller?.visibilityChanged()
        }
        .onDisappear { ChatStore.inFront = nil }
        .onChange(of: PhoneDestinations.shared.pending?.id) { _, id in
            if let previous = transcript.sought?.destination, previous != id { transcript.endSeek() }
        }
        .task(id: MissingPlace(since: transcript.missing, isHere: PhoneHand.shared.standing == .here,
                               reads: transcript.missing == nil ? 0 : PhoneHand.shared.wholeReads, trouble: store.shownReadError)) {
            await transcript.findMissing()
        }
        .sheet(isPresented: Binding(get: { transcript.sharedWords != nil }, set: { if !$0 { transcript.sharedWords = nil } }),
               onDismiss: { transcript.controller?.visibilityChanged() }) {
            NavigationStack {
                ScrollView { Text(transcript.sharedWords ?? "").textSelection(.enabled).padding() }
                    .navigationTitle("Shared text")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { transcript.sharedWords = nil } }
            }
        }
        .sheet(isPresented: $showsSetup, onDismiss: { transcript.controller?.visibilityChanged() }) {
            PairingView(onSkip: { showsSetup = false }, onPaired: { showsSetup = false })
        }
    }

    private var visibleConversation: String? {
        guard scene == .active, transcript.uncovered, !showsSetup, PhoneRoom.shared.composer?.presented == nil else { return nil }
        return ChatStore.cleanSessionID(store.shownConversation)
    }

    private var input: MobileTranscriptInput {
        let session = store.shownConversation
        let page = store.transcriptPage
        let messages = ChatSample.isOn ? ChatSample.messages : store.projectedMessages(in: page)
        let records = ChatSample.isOn ? ChatSample.records : page.records
        let live = messages.last { $0.isStreaming }
        let matters = Set(messages.compactMap(\.matter)).union(records.lazy.filter { $0.face?.asks == true }.compactMap(\.askedMatter))
        return MobileTranscriptInput(
            sessionKey: session ?? "",
            opening: session.flatMap { ChatSession.opening(of: $0, among: ConversationShelf.shared.sessions) },
            messages: messages,
            records: records,
            liveMessageID: live?.id,
            waitingLine: live?.text.isEmpty == true ? PhoneTurnActivity.shared.display(for: bridgeClient).line ?? "Thinking" : "",
            ownStates: ChatSample.isOn ? [:] : store.ownMessageStates(messages, wait: bridgeClient.interruption),
            since: ChatSample.isOn ? nil : transcript.since(in: session ?? ""),
            doings: ChatSample.isOn ? [] : transcript.doings(sync.faces["today"], in: session ?? ""),
            waitingApprovals: ChatSample.isOn ? Set(ChatSample.approvals.filter { $0.outcome == .pending }.map(\.id))
                : ConversationApprovals.waiting(in: store.selectedSessionID, approvals: sync.approvals),
            inbox: transcript.inbox(sync.faces["inbox"], for: matters),
            canLoadOlder: page.hasOlder,
            hasNewer: page.hasNewer,
            isLoadingHistory: store.isLoadingHistory,
            expired: Set(messages.filter { store.isExpiredRequest($0) }.map(\.id)),
            retries: Set(store.queuedSendsForSelectedSession.compactMap { $0.stopped != nil && !$0.isHeldBack && $0.withdrawal == nil && store.canDeliverQueuedSend($0) ? $0.id : nil }),
            sendsEnabled: !(store.isLoading || store.isSwitchingSession)
        )
    }

    private var actions: MobileTranscriptActions {
        MobileTranscriptActions(
            conversation: store.shownConversation ?? "",
            extend: { session, earlier in Task { await store.extendHistory(in: session, earlier: earlier) } },
            sendNow: { id in if store.sendNow(messageId: id, client: bridgeClient) { transcript.goToLatest() } },
            retrySend: { id in if store.sendQueuedNow(id) { transcript.goToLatest() } },
            openPlace: { place in if let words = router.follow(place) { SystemToastCenter.shared.push(info: words) } },
            openThing: { thing, source in PhoneRoom.shared.open(thing, from: source) },
            canRegenerate: store.regenerationTarget != nil,
            regenerate: { id, session in
                store.regenerate(id, in: session, client: bridgeClient, controls: .phone) { transcript.goToLatest() }
            },
            canReadAloud: voiceOutput.canOfferReading,
            isReading: voiceOutput.isSpeaking,
            canContinue: { voiceOutput.canContinue($0) },
            readAloud: { voiceOutput.speak($0, requested: true, continuing: $1) },
            stopReading: { voiceOutput.stop() }
        )
    }

    private var emptyWords: (title: String?, line: String)? {
        if !pairingStore.isICloudSigned { return ("Write your first question here", IOSPairingPresentation.macDependence) }
        if let wait = bridgeClient.interruption { return (nil, wait.line) }
        if bridgeClient.connection.pairing.state == .broken { return (nil, bridgeClient.line) }
        if store.isStillComing { return (nil, "I'm getting our conversation from your Mac.") }
        return store.shownConversation == nil ? (nil, "We haven't talked yet. Say anything.") : nil
    }

    @ViewBuilder private var nothingYet: some View {
        if let copy = emptyWords {
            VStack(spacing: 12) {
                if let title = copy.title {
                    Text(title)
                        .font(.system(.title, design: .serif))
                        .foregroundStyle(AlivePalette.text)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(copy.line)
                    .font(.body)
                    .foregroundStyle(AlivePalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !pairingStore.isICloudSigned {
                    Button { showsSetup = true } label: {
                        Text("Set up your Mac")
                    }
                    .buttonStyle(.nativeAgentMain)
                    .padding(.top, 10)
                } else if let update = bridgeClient.interruption?.update {
                    MacUpdateLink(url: update)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 320)
            .padding(24)
            .padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }
}

struct ChatLatestButton: View {
    let transcript: MobileTranscriptHandle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if !transcript.isAtEnd {
                Button { transcript.goToLatest() } label: {
                    Label("Latest", systemImage: "arrow.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(AlivePalette.text)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .aliveGlass(in: Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.trailing, NativeAgentMobileTheme.Spacing.lg)
                .padding(.bottom, 8)
                .transition(.opacity)
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.liftCurve, reduceMotion: reduceMotion), value: transcript.isAtEnd)
    }
}

private struct MissingPlace: Equatable {
    let since: TranscriptSince?
    let isHere: Bool
    let reads: Int
    let trouble: String?
}

private struct MobileTranscriptIssue: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NativeAgentMobileTheme.Radius.composer, style: .continuous)
        Text(text)
            .font(.caption)
            .foregroundStyle(AlivePalette.trouble)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(AlivePalette.solidSurface, in: shape)
            .overlay {
                shape.strokeBorder(AlivePalette.hairline, lineWidth: NativeAgentMobileTheme.Layout.hairline)
            }
            .padding(.horizontal, NativeAgentMobileTheme.Spacing.lg)
            .padding(.top, NativeAgentMobileTheme.Spacing.sm)
    }
}

private struct TranscriptEnd: Shape {
    let above: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, rect.height - max(0, above))))
    }
}
