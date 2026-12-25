import AppKit
import Foundation
import Observation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatView+ShellColumn.swift` | `ChatView`: conversation sections that hold their rows and folds, narrowed in the window as the search is typed, by words made ready off main when a row changes, with the body’s matches folded in, archive and row commands |

private struct ShellConversationSections: Equatable {
    var rows: [String] = []
    var working: [String] = []
    var briefs: [String] = []
    var ids: [String] { rows + briefs + working }
    var isEmpty: Bool { rows.isEmpty && briefs.isEmpty && working.isEmpty }

    init(_ face: SessionListFace) { rows = face.rows; working = face.working; briefs = face.briefs }

    mutating func keep(_ kept: (String) -> Bool) {
        rows.removeAll { !kept($0) }; working.removeAll { !kept($0) }; briefs.removeAll { !kept($0) }
    }
}

struct ChatConversationsColumn: View {
    let layout: SurfaceLayoutAvailability
    @Binding var sessionSearch: String
    let sessionSearchID: UUID

    @Environment(AppModel.self) private var appModel
    @Environment(\.layoutProfile) private var layoutProfile
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    @State private var renamingSessionId: String? = nil
    @State private var folds: [String: Bool] = [:]
    @State private var words: [String: SearchWords]?

    private var list: SessionListFace {
        appModel.face.slot(.sessions).value(as: SessionListFace.self) ?? SessionListFace()
    }

    private var sessionSearchQuery: String {
        sessionSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var searchAnswer: SessionListFace? {
        let answer = appModel.face.slot(.sessionSearch(sessionSearchID)).value(as: SessionSearchFace.self)
        return answer?.query == sessionSearchQuery ? answer?.sections : nil
    }

    private var sections: ShellConversationSections {
        let list = self.list, query = sessionSearchQuery
        let started = appModel.unlistedConversations(list)
        let empty = Set(list.emptyIDs + started), pinned = Set(list.navigationIDs)
        var sections = ShellConversationSections(list)
        sections.rows = started + sections.rows
        sections.keep { !empty.contains($0) || pinned.contains($0) || $0 == appModel.activeChatSessionId || appModel.holdsUnsentWork($0) }
        guard !query.isEmpty, let words else { return sections }
        let found = Set(searchAnswer.map { ShellConversationSections($0).ids } ?? []), typed = SearchWords.each(in: query)
        sections.keep { id in found.contains(id) || words[id].map { row in typed.allSatisfy { row.contains($0) } } == true }
        return sections
    }

    private func readyWords() async {
        words = nil
        guard !sessionSearchQuery.isEmpty else { return }
        for await rows in Observations({ [appModel] in appModel.conversationWords() }) {
            let ready = await SearchWords.prepared(rows)
            guard !Task.isCancelled else { return }
            words = ready
        }
    }

    var body: some View {
        ShellRoom { column }
            .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
            .padding(.bottom, NativeAgentSpacing.lg)
            .onChange(of: list.allIDs) { _, ids in
                if let id = renamingSessionId, !ids.contains(id) { renamingSessionId = nil }
            }
            .onChange(of: layout) { folds = [:] }
            .task(id: sessionSearchQuery.isEmpty) { await readyWords() }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if let failure = layout.failure {
                Text(failure.localizedDescription).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                ViewThatFits(in: .horizontal) {
                    Text(ChatShellCopy.conversationsTitle).fixedSize()
                    Image(systemName: "bubble.left.and.bubble.right").accessibilityLabel(ChatShellCopy.conversationsTitle)
                }
                .font(ShellType.columnTitle)
                .foregroundStyle(ShellInk.text)
                Spacer(minLength: NativeAgentSpacing.xs)
                ChatSidebarArchiveButton()

                Button { appModel.startConversation() } label: {
                    ViewThatFits(in: .horizontal) {
                        Text("New").fixedSize()
                        Image(systemName: "plus")
                    }
                }
                .buttonStyle(.shellPlain)
                .font(ShellType.labelSemibold)
                .help("New chat")
                .accessibilityLabel("New chat")
                .accessibilityIdentifier("chat.conversations.new")
                .ownControl(.newChat)
            }
            .padding(.horizontal, NativeAgentSpacing.sm)
            .padding(.bottom, NativeAgentSpacing.md)

            NativeSearchField(text: $sessionSearch, prompt: "Search",
                              identifier: "chat.conversations.search",
                              accessibilityLabel: "Search conversations")
                .faceInput()
                .padding(.bottom, NativeAgentSpacing.sm)
                .modifier(FaceObservation(demand: .sessionSearch(view: sessionSearchID, query: sessionSearchQuery)))

            PanelStaleNoticeView(item: .chat)
            SessionNavigationNotice()

            let sections = self.sections
            List(selection: Binding<String?>(
                get: { quietOffscreenRead ? nil : appModel.activeChatSessionId },
                set: { id in
                    let hand = NSApp.currentEvent.map { event in
                        [.leftMouseDown, .leftMouseUp, .rightMouseUp, .keyDown, .keyUp].contains(event.type)
                            && ProcessInfo.processInfo.systemUptime - event.timestamp < 2
                    } ?? false
                    guard let id, id != appModel.activeChatSessionId, renamingSessionId == nil, hand || appModel.activeChatSessionId.isEmpty,
                          sections.ids.contains(id) else { return }
                    appModel.openConversation(id)
                }
            )) {
                if sections.isEmpty, sessionSearchQuery.isEmpty || searchAnswer != nil {
                    SessionListEmptyNotice(searchQuery: sessionSearch).selectionDisabled()
                }
                ForEach(layout.contentNames("chat", profile: layoutProfile), id: \.self) { block in
                    switch block {
                    case "rows":
                        ForEach(sections.rows, id: \.self) { sessionID in
                            shellSessionRow(sessionID).tag(sessionID)
                        }
                    case "briefs" where !sections.briefs.isEmpty:
                        group("briefs", ChatShellCopy.briefsRowTitle, sections.briefs)
                    case "working" where !sections.working.isEmpty:
                        group("working", ChatShellCopy.workingRowTitle(agentName: appModel.agentAddressName), sections.working)
                    default:
                        EmptyView()
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .opacity(appModel.face.slot(.sessionNavigation).select("indexFailed", as: SessionNavigationFace.self) { $0?.issue != nil } ? 0.55 : 1)
        }
        .padding(.horizontal, NativeAgentShellLayout.conversationsInset)
    }

    private func group(_ block: String, _ title: String, _ sessions: [String]) -> some View {
        let open = fold(block)
        let holdsPlace = !open.wrappedValue && sessions.contains(appModel.activeChatSessionId)
        return Section(isExpanded: open) {
            ForEach(sessions, id: \.self) { sessionID in
                shellSessionRow(sessionID).tag(sessionID)
            }
        } header: {
            Text("\(title)  \(sessions.count)")
                .font(ShellType.captionSemibold)
                .foregroundStyle(holdsPlace ? ShellInk.text : ShellInk.quiet)
                .accessibilityValue(holdsPlace ? "Holds the open conversation" : "")
        }
    }

    private func fold(_ block: String) -> Binding<Bool> {
        guard case .available(let document) = layout else { return .constant(true) }
        return Binding(get: { folds[block] ?? document.expanded("chat", block) }, set: { open in
            folds[block] = open
            Task {
                await appModel.performChatMutation(.setSurfaceExpanded(surface: "chat", block: block, open: open),
                    success: "Conversation section saved")
            }
        })
    }

    private func shellSessionRow(_ sessionID: String) -> some View {
        ShellSessionFaceRow(sessionID: sessionID, selected: sessionID == appModel.activeChatSessionId,
            renaming: renamingSessionId == sessionID,
            quietSelection: quietOffscreenRead && sessionID == appModel.activeChatSessionId,
            onRenameBegin: { renamingSessionId = sessionID },
            onRenameEnd: { title in
                if renamingSessionId == sessionID { renamingSessionId = nil }
                if let title { appModel.renameConversation(sessionID, to: title) }
            })
            .equatable()
    }
}

extension ChatView {
    var latestPillAnimation: Animation? {
        Animation.respecting(NativeAgentMotion.spring, reduceMotion: reduceMotion)
    }

    var latestPillTransition: AnyTransition {
        NativeAgentMotion.pop(reduceMotion: reduceMotion, anchor: .bottom)
    }

    var latestPillOverlay: some View {
        ChatLatestPillGate(handle: transcriptHandle, animation: latestPillAnimation) {
            ChatLatestPill(sessionID: appModel.activeChatSessionId) { transcriptLatestRequest &+= 1 }
                .padding(.top, NativeAgentSpacing.lg)
                .padding(.bottom, NativeAgentSpacing.lg)
                .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .bottom)
                .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
                .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
                .frame(maxWidth: .infinity, alignment: .bottom)
                .transition(latestPillTransition)
        }
        .id(ObjectIdentifier(transcriptHandle))
    }
}

struct ChatLatestPill: View {
    let sessionID: String
    let action: () -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HouseGlassContainer(spacing: 0) {
            Button(action: action) {
                Label("Latest", systemImage: "arrow.down.circle.fill")
                    .font(ShellType.captionMedium)
                    .symbolEffect(
                        .bounce,
                        options: .nonRepeating,
                        value: reduceMotion ? nil : appModel.face.slot(.conversation(session: sessionID))
                            .select("latest", as: ConversationFace.self) { $0?.said?.message }
                    )
                    .padding(.horizontal, NativeAgentSpacing.md)
                    .frame(minHeight: NativeAgentShellLayout.controlHeight)
                    .houseSurface(in: Capsule(), interactive: true, opaqueFill: NativeAgentShell.room)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("chat.latest")
            .accessibilityLabel("Jump to latest message")
        }
    }
}

struct ChatLatestPillGate<Pill: View>: View {
    let handle: TranscriptDocumentHandle
    let animation: Animation?
    @ViewBuilder let pill: () -> Pill

    var body: some View {
        let shows = !handle.isAtEnd && !handle.turnLineRides
        ZStack(alignment: .bottomTrailing) {
            if shows { pill() }
        }
        .animation(animation, value: shows)
        .onChange(of: shows, initial: true) { _, now in handle.latestShown = now }
        .onDisappear { handle.latestShown = false }
    }
}

struct ChatSidebarArchiveButton: View {
    @Environment(AppModel.self) private var appModel
    @State private var failure: String?
    @State private var isArchiving = false

    var body: some View {
        Button {
            let session = appModel.activeChatSessionId
            isArchiving = true
            Task {
                do { try await appModel.archiveChat(session) }
                catch {
                    appModel.setFailureStatus(error, action: "archive this chat")
                    failure = appModel.statusText
                }
                isArchiving = false
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                Text("Archive").fixedSize()
                Image(systemName: "archivebox")
            }
            .font(ShellType.labelSemibold)
        }
        .buttonStyle(.shellPlain)
        .disabled(appModel.activeChatSessionId.isEmpty || isArchiving || !appModel.conversationIsOpen(appModel.activeChatSessionId))
        .help("Archive active chat")
        .accessibilityLabel("Archive active chat")
        .alert("Couldn’t archive conversation", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "The conversation was not archived.")
        }
    }
}
