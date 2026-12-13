import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `SessionFaceProjection.swift` | Publish ordered session-list, navigation and search faces |

actor SessionFaceProjection {
    struct Input: Sendable, Equatable {
        let sessions: [ChatSession]
        let openings: [String: ChatShellOpeningLine.OpeningLine]
        let pins: [String]
        let pinsKnown: Bool
        let anchor: String?
        let unread: Set<String>
        let streaming: Set<String>
        let active: [String: String]
        let loaded: Bool
        let indexIssue: String?
        let navigationIssue: String?
    }
    private struct RowInput: Equatable {
        let session: ChatSession
        let opening: ChatShellOpeningLine.OpeningLine?
        let unread: Bool
        let pinned: Bool?
        let running: Bool
    }
    private struct Words {
        let title: String
        let preview: String
        let surface: String
        let date: Date?
        let sidebarTitle: String
        let sidebarPreview: String
        let isWorking: Bool
        let isAgentOwn: Bool
    }
    private let source: FaceFeedSource
    private let dataRoot: URL
    private var previous: Input?
    private var previousRunning: Set<String>?
    private var rowInputs: [String: RowInput] = [:]
    private var rows: [String: SessionRowFace] = [:]
    private var words: [String: Words] = [:]
    private var list: SessionListFace?
    private var navigation: SessionNavigationFace?
    private struct SearchObserver {
        let lease: UUID
        let query: String
    }
    private var searchObservers: [UUID: SearchObserver] = [:]
    private var searchLists: [UUID: SessionSearchFace] = [:]

    init(source: FaceFeedSource, dataRoot: URL) { self.source = source; self.dataRoot = dataRoot }

    func observeSearch(_ query: String, viewID: UUID) async {
        guard !query.isEmpty else { return }
        let id = UUID()
        let (lifetime, end) = AsyncStream<Void>.makeStream()
        defer { end.finish() }
        searchObservers[viewID] = SearchObserver(lease: id, query: query)
        await postSearch(viewID)
        for await _ in lifetime {}
        await endSearch(viewID, lease: id)
    }

    private func endSearch(_ viewID: UUID, lease: UUID) async {
        guard searchObservers[viewID]?.lease == lease else { return }
        searchObservers[viewID] = nil
        searchLists[viewID] = nil
        await source.remove(.sessionSearch(viewID))
    }

    private func postSearch(_ viewID: UUID) async {
        guard var next = list, let query = searchObservers[viewID]?.query else { return }
        let matching = Set(words.compactMap { id, text in
            text.sidebarTitle.contains(query) || text.sidebarPreview.contains(query) ? id : nil
        })
        next.rows = next.rows.filter { matching.contains($0) }
        next.working = next.working.filter { matching.contains($0) }
        next.briefs = next.briefs.filter { matching.contains($0) }
        next.emptyIDs = next.emptyIDs.filter { matching.contains($0) }
        let answer = SessionSearchFace(query: query, sections: next)
        if searchLists[viewID] != answer {
            searchLists[viewID] = answer
            await source.post(answer, at: .sessionSearch(viewID))
        }
    }

    func post(_ input: Input) async {
        let running = Set(ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).map(\.sessionId))
            .union(input.streaming).union(input.active.keys)
        guard previous != input || previousRunning != running else { return }
        let listChanged = previous?.sessions != input.sessions || previous?.openings != input.openings
            || previous?.pins != input.pins || previous?.anchor != input.anchor
        previous = input
        previousRunning = running
        var seen = Set<String>()
        let sessions = input.sessions.filter { seen.insert($0.id).inserted }
        let ids = Set(sessions.map(\.id))
        for session in sessions {
            let next = RowInput(session: session, opening: input.openings[session.id], unread: input.unread.contains(session.id),
                                pinned: input.pinsKnown ? input.pins.contains(session.id) : nil, running: running.contains(session.id))
            guard rowInputs[session.id] != next else { continue }
            let prepared: Words
            if let prior = rowInputs[session.id], prior.session == next.session, prior.opening == next.opening,
               let cached = words[session.id] {
                prepared = cached
            } else {
                let stamp = session.messageCount == 0 ? session.createdAt : next.opening?.lastTurn
                let title = ChatShellConversationRow.faceTitle(session.displayTitle)
                let preview = ChatShellConversationRow.preview(for: session)
                prepared = Words(title: title, preview: ChatShellConversationRow.listPreview(preview, title: title),
                    surface: ChatShellConversationRow.surface(for: session),
                    date: stamp.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst),
                    sidebarTitle: session.title.lowercased(), sidebarPreview: session.lastMessagePreview?.lowercased() ?? "",
                    isWorking: ChatShellConversationRow.isWorking(session),
                    isAgentOwn: ChatShellConversationRow.isAgentOwn(session, reading: input.openings))
                words[session.id] = prepared
            }
            rowInputs[session.id] = next
            let row = SessionRowFace(title: prepared.title, preview: prepared.preview, surface: prepared.surface, date: prepared.date,
                isUnread: next.unread, isPinned: next.pinned, isRunning: next.running, issue: next.opening?.issue)
            if rows[session.id] != row {
                rows[session.id] = row
                await source.post(row, at: .session(session.id))
            }
        }
        for id in Set(rows.keys).subtracting(ids) {
            if let row = rows.removeValue(forKey: id) {
                await source.post(SessionRowFace(title: row.title, preview: row.preview, surface: row.surface, date: row.date,
                    isUnread: row.isUnread, isPinned: row.isPinned, isRunning: row.isRunning,
                    isPresent: false, issue: row.issue), at: .session(id))
            }
            rowInputs[id] = nil
            words[id] = nil
        }
        if listChanged {
            let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
            var next = SessionListFace()
            next.allIDs = sessions.map(\.id)
            next.pinnedIDs = input.pins
            next.navigationIDs = ConversationAnchor.merged(into: input.pins, anchorSessionId: input.anchor)
                .filter { byID[$0].map { $0.archived != true } == true }
            let navigationIDs = Set(next.navigationIDs)
            let ordered = next.navigationIDs.compactMap { byID[$0] } + sessions.filter { !navigationIDs.contains($0.id) }
            for session in ordered {
                guard let prepared = words[session.id] else { continue }
                if session.messageCount == 0 { next.emptyIDs.append(session.id) }
                if prepared.isWorking { next.working.append(session.id) }
                else if !navigationIDs.contains(session.id), prepared.isAgentOwn {
                    next.briefs.append(session.id)
                } else { next.rows.append(session.id) }
            }
            if list != next { list = next; await source.post(next, at: .sessions) }
            for viewID in Array(searchObservers.keys) { await postSearch(viewID) }
        }
        let issues = [input.indexIssue, input.navigationIssue].compactMap { $0 }
        let status = SessionNavigationFace(hasLoadedIndex: input.loaded,
            issue: issues.isEmpty ? nil : issues.joined(separator: "\n"))
        if navigation != status { navigation = status; await source.post(status, at: .sessionNavigation) }
    }
}
