import AppKit
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `ChatTranscriptRoom.swift` | The room of the conversation the user is in: the last few stay drawn behind the open conversation while memory is available so coming back shows their words and place at once, an empty one can be typed into before the body has it, and a refusal is said here with Try again and one step back |

@MainActor
final class ChatTranscriptRooms {
    static let limit = 4
    private var read: [String] = []
    private var handles: [String: TranscriptDocumentHandle] = [:]

    func handle(for session: String) -> TranscriptDocumentHandle {
        if let handle = handles[session] { return handle }
        let handle = TranscriptDocumentHandle()
        handles[session] = handle
        return handle
    }

    func documents(reading session: String?, short: Bool) -> [String] {
        if short { read.removeAll { $0 != session && handles[$0]?.controller?.asksForMore != true } }
        if let session, read.last != session {
            read.removeAll { $0 == session }
            read.append(session)
            read.removeFirst(max(0, read.count - Self.limit))
        }
        return read
    }

    func moved(from left: String, to session: String) {
        handles[left]?.controller?.endConversation(startingWith: session)
        handles[session]?.controller?.endConversation(startingWith: session)
    }
}

struct ChatTranscriptRoom: View {
    let sessionID: String
    let clearance: ChatComposerClearance
    let rooms: ChatTranscriptRooms
    @State private var short = MemoryPressureSense.isShort
    @Environment(AppModel.self) private var appModel
    @Environment(\.chatStage) private var chatStage
    private var chatPageIsVisible: Bool { chatStage.shown }
    private var inlineCards: CardControls { CardControls.shared }

    var body: some View {
        let place = appModel.chatPlaces[sessionID]
        let empty = appModel.conversationIsEmpty(sessionID)
        let reads = !sessionID.isEmpty && !empty && place?.refusal == nil
        ZStack(alignment: .top) {
            ForEach(rooms.documents(reading: reads ? sessionID : nil, short: short), id: \.self) { session in
                document(session, shown: reads && session == sessionID)
            }
            if let reason = place?.refusal {
                ChatPlaceRefusal(session: sessionID, reason: reason, back: place?.back)
            } else if empty {
                emptyRoom
            } else if sessionID.isEmpty {
                ChatWaitingLine(text: "Opening the conversation…")
            }
        }
        .transcriptFind(reads ? rooms.handle(for: sessionID).find : nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(FaceObservation(demand: appModel.conversationDemand(sessionID)))
        .liveTask {
            for await level in MemoryPressureSense.changes { short = level != .normal }
        }
        .onChange(of: sessionID) { rooms.moved(from: $0, to: $1) }
    }

    private func document(_ session: String, shown: Bool) -> some View {
        let handle = rooms.handle(for: session)
        let inset = shown && chatPageIsVisible ? clearance.clearance() : handle.controller?.scrollView.contentInsets.bottom ?? 0
        return TranscriptDocumentView(sessionID: session, bottomInset: inset, handle: handle)
            .ignoresSafeArea(.container, edges: .bottom)
            .environment(\.transcriptOpenSettings) { [inlineCards] in inlineCards.openPage(.settings) }
            .faceStage(\.chatStage, shown: shown && chatPageIsVisible)
            .modifier(FaceObservation(demand: appModel.conversationDemand(session)))
            .opacity(shown ? 1 : 0)
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
    }

    private var emptyRoom: some View {
        GeometryReader { geometry in
            ScrollView {
                let readiness = appModel.providerReadiness
                VStack(spacing: 0) {
                    switch readiness {
                    case .loading: ShellLoadingState(text: "I’m checking your accounts…")
                    case .unavailable(let reason):
                        NativeEmptyState(title: "I couldn’t read your accounts", detail: reason,
                                         action: ShellStateAction(title: "Read accounts again") {
                                             Task { await appModel.loadProvidersForChat() }
                                         })
                    case .needsConnection: EmptyView()
                    case .needsChatModel:
                        NativeEmptyState(title: "Choose a Chat model", detail: "An account is connected. Chat begins once its model is chosen.",
                                         action: ShellStateAction(title: "Open Providers") { inlineCards.openPage(.providers) })
                    case .ready, .retainedModel:
                        ShellEmptyRoom(personaName: appModel.agentDisplayName, draft: appModel.composerDraft(for: sessionID))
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

struct ChatPlaceRefusal: View {
    let session: String
    let reason: String
    let back: String?
    @Environment(AppModel.self) private var appModel

    var body: some View {
        NativeEmptyState(
            title: ChatShellCopy.unopenedTitle,
            detail: reason + (appModel.heldForConversation(session).map { "\n\nI’m holding " + $0 + " until a conversation opens." } ?? ""),
            action: ShellStateAction(title: "Try again") { appModel.retryConversation() },
            way: back == nil ? nil : ShellStateAction(title: "Back") { appModel.leaveConversation() }
        )
        .textSelection(.enabled)
        .onAppear { AccessibilityNotification.Announcement(ChatShellCopy.unopenedTitle + ". " + reason).post() }
    }
}
