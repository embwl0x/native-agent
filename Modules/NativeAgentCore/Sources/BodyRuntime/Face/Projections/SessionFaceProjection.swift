import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `SessionFaceProjection.swift` | Publish changed rows, ordered session lists, navigation and active searches together from each session snapshot |

actor SessionFaceProjection {
    struct Input: Sendable, Equatable {
        let sessions: [ChatSession]
        let openings: [String: ChatShellOpeningLine.OpeningLine]
        let pins: [String]
        let pinsKnown: Bool
        let anchor: String?
        let unread: Set<String>
        let arrivals: [SessionNavigationFace.Arrival]
        let readings: [String: ReplyReading]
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
        if let answer = changedSearch(viewID) { await source.post(answer, at: .sessionSearch(viewID)) }
        for await _ in lifetime {}
        await endSearch(viewID, lease: id)
    }

    private func endSearch(_ viewID: UUID, lease: UUID) async {
        guard searchObservers[viewID]?.lease == lease else { return }
        searchObservers[viewID] = nil
        searchLists[viewID] = nil
        await source.remove(.sessionSearch(viewID))
    }

    private func changedSearch(_ viewID: UUID) -> SessionSearchFace? {
        guard var next = list, let query = searchObservers[viewID]?.query else { return nil }
        let sought = FindWords(query)
        let matching = Set(words.compactMap { id, text in
            [text.title, text.sidebarTitle, text.sidebarPreview].contains { sought?.first(in: $0) != nil } ? id : nil
        })
        next.rows = next.rows.filter { matching.contains($0) }
        next.working = next.working.filter { matching.contains($0) }
        next.briefs = next.briefs.filter { matching.contains($0) }
        next.emptyIDs = next.emptyIDs.filter { matching.contains($0) }
        next.uncountedIDs = next.uncountedIDs.filter { matching.contains($0) }
        let answer = SessionSearchFace(query: query, sections: next)
        guard searchLists[viewID] != answer else { return nil }
        searchLists[viewID] = answer
        return answer
    }

    func post(_ input: Input) async {
        let running = Set(ChatCancelFlag.inFlightTurns(dataRoot: dataRoot).map(\.sessionId))
            .union(input.streaming).union(input.active.keys)
        guard previous != input || previousRunning != running else { return }
        let listChanged = previous?.sessions != input.sessions || previous?.openings != input.openings
            || previous?.pins != input.pins || previous?.anchor != input.anchor
        previous = input
        previousRunning = running
        var changes: [FaceKey: AnyFaceValue] = [:]
        var ids = Set<String>()
        let sessions = input.sessions.filter { ids.insert($0.id).inserted }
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
                changes[.session(session.id)] = AnyFaceValue(row)
            }
        }
        for id in rows.keys where !ids.contains(id) {
            if let row = rows.removeValue(forKey: id) {
                changes[.session(id)] = AnyFaceValue(SessionRowFace(title: row.title, preview: row.preview, surface: row.surface, date: row.date,
                    isUnread: row.isUnread, isPinned: row.isPinned, isRunning: row.isRunning,
                    isPresent: false, issue: row.issue))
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
                if session.messageCount == nil { next.uncountedIDs.append(session.id) }
                if prepared.isWorking { next.working.append(session.id) }
                else if !navigationIDs.contains(session.id), prepared.isAgentOwn {
                    next.briefs.append(session.id)
                } else { next.rows.append(session.id) }
            }
            if list != next { list = next; changes[.sessions] = AnyFaceValue(next) }
            for viewID in searchObservers.keys {
                if let answer = changedSearch(viewID) { changes[.sessionSearch(viewID)] = AnyFaceValue(answer) }
            }
        }
        let issues = [input.indexIssue, input.navigationIssue].compactMap { $0 }
        let status = SessionNavigationFace(hasLoadedIndex: input.loaded,
            issue: issues.isEmpty ? nil : issues.joined(separator: "\n"), arrivals: input.arrivals, readings: input.readings)
        if navigation != status { navigation = status; changes[.sessionNavigation] = AnyFaceValue(status) }
        if !changes.isEmpty { await source.post(changes) }
    }
}
