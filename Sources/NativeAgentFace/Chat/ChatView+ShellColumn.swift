import AppKit
import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ChatView+ShellColumn.swift` | `ChatView`: identity-only conversation sections, archive and row commands |

let chatSessionDragType = "com.nativeagent.chat-session"
let chatSessionDropTypes = [chatSessionDragType]

private struct SidebarSessionSections: Equatable {
    var rows: [String]
    var working: [String]
    var briefs: [String]
    var empty: [String]
    var navigation: [String]

    init(rows: [String], working: [String], briefs: [String], empty: [String], navigation: [String]) {
        self.rows = rows; self.working = working; self.briefs = briefs; self.empty = empty; self.navigation = navigation
    }

    init(_ face: SessionListFace) {
        rows = face.rows; working = face.working; briefs = face.briefs
        empty = face.emptyIDs; navigation = face.navigationIDs
    }
}

struct ChatConversationsColumn: View {
    let layout: SurfaceLayoutAvailability
    @Binding var sessionSearch: String
    @Binding var sessionSearchID: UUID
    let onPin: (String) -> Void
    let onUnpin: (String) -> Void
    let onRename: (String, String) -> Void

    @Environment(AppModel.self) private var appModel
    @Environment(\.layoutProfile) private var layoutProfile
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead

    @State private var renamingSessionId: String? = nil

    private var chatSessionIDs: Set<String> {
        appModel.face.slot(.sessions).select("membership", as: SessionListFace.self) { Set($0?.allIDs ?? []) }
    }

    private var sessionSearchQuery: String {
        sessionSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var sidebarSessionSections: SidebarSessionSections? {
        if sessionSearchQuery.isEmpty {
            return appModel.face.slot(.sessions).select("sidebarSections", as: SessionListFace.self) {
                $0.map(SidebarSessionSections.init)
            }
        }
        let answer = appModel.face.slot(.sessionSearch(sessionSearchID)).select("sidebarSearch", as: SessionSearchFace.self) { $0 }
        guard let answer, answer.query == sessionSearchQuery else { return nil }
        return SidebarSessionSections(answer.sections)
    }

    private var shellConversationSections: (rows: [String], working: [String], briefs: [String]) {
        guard let sections = sidebarSessionSections else { return ([], [], []) }
        let empty = Set(sections.empty), pinned = Set(sections.navigation)
        let visible: (String) -> Bool = { id in
            !empty.contains(id) || pinned.contains(id) || id == appModel.activeChatSessionId || shellSessionHasUnsentWork(id)
        }
        let active = appModel.activeChatSessionId
        let activeBrief = sections.briefs.contains(active) ? [active] : []
        return (sections.rows.filter(visible) + activeBrief, sections.working.filter(visible),
                sections.briefs.filter { $0 != active && visible($0) })
    }

    private func shellSessionHasUnsentWork(_ sessionId: String) -> Bool {
        !appModel.chatDraft(for: sessionId).isEmpty
            || !(appModel.chatPendingAttachments[sessionId] ?? []).isEmpty
    }

    var body: some View {
        ShellRoom { column }
            .frame(width: NativeAgentShellLayout.conversationsWidth)
            .padding(.top, NativeAgentShellLayout.columnHeaderTopInset)
            .padding(.bottom, NativeAgentSpacing.lg)
            .onChange(of: chatSessionIDs) {
                if let id = renamingSessionId, !chatSessionIDs.contains(id) {
                    renamingSessionId = nil
                }
            }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            if let failure = layout.failure {
                Text(failure.localizedDescription).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                Text(ChatShellCopy.conversationsTitle)
                    .font(ShellType.columnTitle)
                    .foregroundStyle(ShellInk.text)
                    .lineLimit(1)
                Spacer(minLength: NativeAgentSpacing.xs)
                ChatSidebarArchiveButton()

                Button("New") {
                    Task {
                        await appModel.newChatSession()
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

            let sections = shellConversationSections
            List(selection: Binding<String?>(
                get: { quietOffscreenRead ? nil : appModel.activeChatSessionId },
                set: { id in
                    let hand = NSApp.currentEvent.map { event in
                        [.leftMouseDown, .leftMouseUp, .rightMouseUp, .keyDown, .keyUp].contains(event.type)
                            && ProcessInfo.processInfo.systemUptime - event.timestamp < 2
                    } ?? false
                    guard let id, id != appModel.activeChatSessionId, renamingSessionId == nil, hand || appModel.activeChatSessionId.isEmpty,
                          (sections.rows + sections.briefs + sections.working).contains(id) else { return }
                    Task { await appModel.selectChatSession(id: id) }
                }
            )) {
                if sections.rows.isEmpty && sections.briefs.isEmpty && sections.working.isEmpty {
                    Group {
                        if !sessionSearchQuery.isEmpty, sidebarSessionSections == nil {
                            Text("Searching conversations…").font(ShellType.label).foregroundStyle(ShellInk.quiet)
                        } else {
                            SessionListEmptyNotice(searchQuery: sessionSearch)
                        }
                    }.selectionDisabled()
                }
                ForEach(layout.contentNames("chat", profile: layoutProfile), id: \.self) { block in
                    switch block {
                    case "rows":
                        ForEach(sections.rows, id: \.self) { sessionID in
                            shellSessionRow(sessionID).tag(sessionID)
                        }
                    case "briefs" where !sections.briefs.isEmpty:
                        Section(isExpanded: shellFold("briefs", layout: layout)) {
                            ForEach(sections.briefs, id: \.self) { sessionID in
                                shellSessionRow(sessionID).tag(sessionID)
                            }
                        } header: {
                            Text("\(ChatShellCopy.briefsRowTitle)  \(sections.briefs.count)")
                                .font(ShellType.captionSemibold)
                                .foregroundStyle(ShellInk.quiet)
                        }
                    case "working" where !sections.working.isEmpty:
                        Section(isExpanded: shellFold("working", layout: layout,
                            openWhile: sections.working.contains(appModel.activeChatSessionId))) {
                            ForEach(sections.working, id: \.self) { sessionID in
                                shellSessionRow(sessionID).tag(sessionID)
                            }
                        } header: {
                            Text("\(ChatShellCopy.workingRowTitle(agentName: appModel.agentAddressName))  \(sections.working.count)")
                                .font(ShellType.captionSemibold)
                                .foregroundStyle(ShellInk.quiet)
                        }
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

    private func shellFold(_ block: String, layout: SurfaceLayoutAvailability, openWhile forced: Bool = false) -> Binding<Bool> {
        guard case .available(let document) = layout else { return .constant(true) }
        return Binding(get: { forced || document.expanded("chat", block) },
                set: { open in Task {
                    let result = await appModel.performChatMutation(.setSurfaceExpanded(surface: "chat", block: block, open: open),
                        success: "Conversation section saved")
                    if !result.succeeded { appModel.systemToasts.push(error: appModel.statusText) }
                } })
    }

    private func shellSessionRow(_ sessionID: String) -> some View {
        ShellSessionFaceRow(sessionID: sessionID, selected: sessionID == appModel.activeChatSessionId,
            renaming: renamingSessionId == sessionID,
            quietSelection: quietOffscreenRead && sessionID == appModel.activeChatSessionId,
            onPin: { onPin(sessionID) }, onUnpin: { onUnpin(sessionID) },
            onRenameBegin: { renamingSessionId = sessionID },
            onRenameEnd: { title in
                renamingSessionId = nil
                if let title { onRename(sessionID, title) }
            })
            .equatable()
    }
}

extension ChatView {
    var latestPillAnimation: Animation? {
        Animation.respecting(NativeAgentMotion.spring, reduceMotion: reduceMotion)
    }

    var latestPillTransition: AnyTransition {
        NativeAgentMotion.reveal(reduceMotion: reduceMotion, anchor: .bottom)
    }

    var latestPillOverlay: some View {
        ChatLatestPillGate(handle: transcriptHandle, animation: latestPillAnimation) {
            ChatLatestPill(sessionID: appModel.activeChatSessionId) { transcriptLatestRequest &+= 1 }
                .padding(.top, NativeAgentSpacing.lg)
                .padding(.bottom, composerClearance.clearance(floor: NativeAgentSpacing.lg))
                .frame(maxWidth: NativeAgentShellLayout.roomColumn, alignment: .bottom)
                .padding(.leading, NativeAgentShellLayout.roomLeadingInset)
                .padding(.trailing, NativeAgentShellLayout.roomTrailingInset)
                .frame(maxWidth: .infinity, alignment: .bottom)
                .transition(latestPillTransition)
        }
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
                        value: reduceMotion ? 0 : appModel.face.slot(.conversation(session: sessionID))
                            .select("messageCount", as: ConversationFace.self) { $0?.actions.count ?? 0 }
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
            isArchiving = true
            Task {
                let result = await appModel.archiveActiveChat()
                if !result.succeeded { failure = result.userMessage }
                isArchiving = false
            }
        } label: {
            Text("Archive")
                .font(ShellType.labelSemibold)
        }
        .buttonStyle(.shellPlain)
        .disabled(appModel.activeChatSessionId.isEmpty || isArchiving)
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
