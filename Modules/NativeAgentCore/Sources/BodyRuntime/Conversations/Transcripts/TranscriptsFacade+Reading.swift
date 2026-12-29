import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import Darwin
import Observation
import Synchronization
// Blueprint: | `TranscriptsFacade+Reading.swift` | Read Chat counts, folds and saved cards together without publishing a display or decoding thumbnails for text, single saved messages without opening the rest, and one saved row as the agent is told it with whoever else wrote it |
extension TranscriptsFacade {
    @concurrent public nonisolated func readSessionIdentity(_ id: String) async throws -> NativeAgentShared.ChatSession? {
        let path = DataRootPaths.chatSessionIndex(in: dataRoot)
        return try await DurableFiles.withFileLock(path) {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: path)
            guard let row = rows.first(where: { $0["id"] == .string(id) }) else { return nil }
            return try NativeAgentShared.ChatSession(row: row)
        }
    }

    @concurrent nonisolated func sessionIdentities() async throws -> [NativeAgentShared.ChatSession] {
        let url = DataRootPaths.chatSessionIndex(in: self.dataRoot)
        let rows = try await DurableFiles.withFileLock(url) { try ChatSessionIndexFile.loadObjectRowsForMutation(at: url) }
        let sessions = try rows.map(NativeAgentShared.ChatSession.init(row:))
        await refreshNavigationIdentity()
        return sessions
    }
    typealias PhoneTranscriptRevision = (generation: Int?, version: JSONValue?)

    private nonisolated static func phoneRevision(_ row: [String: JSONValue], version: JSONValue?) -> PhoneTranscriptRevision {
        let count = row["messageCount"]
        let empty = count == .int(0) && (version == nil || version?.objectValue?["bytes"] == .int(0))
        let acknowledged = empty || (version != nil && row[ChatSessionIndexFile.acknowledgedTranscriptKey] == version)
        let generation = acknowledged ? ChatSessionIndexFile.transcriptGeneration(in: row).map { Int(clamping: $0) } : nil
        return (generation, version)
    }

    @concurrent nonisolated func phoneTranscriptRevisions(for ids: [String]) async throws -> [String: PhoneTranscriptRevision] {
        let root = dataRoot
        let index = DataRootPaths.chatSessionIndex(in: root)
        return try await DurableFiles.withFileLock(index) {
            let rows = try ChatSessionIndexFile.snapshot(at: index).byID
            var revisions: [String: PhoneTranscriptRevision] = [:]
            for id in ids {
                guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(id), let row = rows[safeID] else { continue }
                let path = DataRootPaths.liveTranscript(safeID, in: root)
                let version = ChatSessionIndexFile.transcriptVersion(at: path)
                guard version != nil || SnapshotTailOpLog.fileStamp(path) == .absent else { continue }
                let revision = Self.phoneRevision(row, version: version)
                if revision.generation != nil { revisions[id] = revision }
            }
            return revisions
        }
    }

    struct PhoneTranscriptPage: Sendable {
        var messages: [ChatMessage] = []
        var cards = InlineInteractionCoordinator.CollapsedCards(pairs: [], counts: [:], foldedCount: 0)
    }

    private nonisolated static func phonePositions<Beside: Sendable>(
        sessionID: String, root: URL, keeping: Bool = true, beside: @Sendable (SnapshotTailOpLog.FileStamp) -> Beside
    ) async throws -> (positions: PhonePositions?, beside: Beside) {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionID) == sessionID else { throw CocoaError(.fileReadInvalidFileName) }
        let path = try SessionHistoryReader(dataRoot: root).transcriptPath(for: sessionID, transcriptURL: nil)
        let read = try await DurableFiles.withFileLock(path) {
            let transcript = try await StandingTranscripts.now(sessionID, at: path, keeping: keeping).value
            return (transcript: transcript, beside: beside(transcript?.stamp ?? .absent))
        }
        return (read.transcript?.positions, read.beside)
    }

    private nonisolated static func phoneCard(_ id: String, sessionID: String, root: URL, lifeID: String) async throws -> InlineInteraction? {
        guard let card = try await phonePositions(sessionID: sessionID, root: root, beside: { _ in true }).positions?.card(id) else { return nil }
        return try TurnRunner.checkedInlineInteraction(in: .object(try card.opened()), lifeID: lifeID)
    }

    struct PhoneReading: Sendable {
        let session: String
        let lifeID: String
        let positions: PhonePositions
        let revision: PhoneTranscriptRevision
    }

    @concurrent nonisolated func phoneReading(safeSessionId: String, keeping: Bool = true) async throws -> PhoneReading {
        let root = dataRoot, index = DataRootPaths.chatSessionIndex(in: root)
        let read = try await Self.phonePositions(sessionID: safeSessionId, root: root, keeping: keeping) { stamp in
            (row: Result { try ChatSessionIndexFile.snapshot(at: index).byID[safeSessionId] },
             version: stamp == .absent ? nil : ChatSessionIndexFile.transcriptVersion(stamp))
        }
        guard let row = try read.beside.row.get() else {
            throw DeviceSyncError.underlying(message: "The saved conversation is unavailable.")
        }
        guard read.positions?.isEmpty == false || row["messageCount"] == .int(0) else {
            throw DeviceSyncError.underlying(message: "The saved conversation is empty, but the index does not confirm it.")
        }
        return PhoneReading(session: safeSessionId, lifeID: try DataRootLife.current(in: root), positions: read.positions ?? PhonePositions([], of: safeSessionId),
                            revision: Self.phoneRevision(row, version: read.beside.version))
    }

    nonisolated func stands(_ reading: PhoneReading) -> Bool {
        guard let now = SnapshotTailOpLog.fileStamp(DataRootPaths.liveTranscript(reading.session, in: dataRoot)) else { return false }
        return (now == .absent ? nil : ChatSessionIndexFile.transcriptVersion(now)) == reading.revision.version
    }

    @concurrent nonisolated func readPhoneRows(_ rows: [Int], of reading: PhoneReading) async throws -> PhoneTranscriptPage {
        try await prepared(try reading.positions.rows(rows, sessionID: reading.session, lifeID: reading.lifeID, keeping: false),
                           of: reading.session)
    }

    private nonisolated func prepared(_ read: PhoneTranscriptPage, of session: String) async throws -> PhoneTranscriptPage {
        guard !read.messages.isEmpty else { return read }
        let root = dataRoot, lifeID = try DataRootLife.current(in: root)
        var page = read
        page.messages = try await prepareTranscriptProjection(TranscriptReadout(messages: read.messages),
            sessionID: session, collapsedCards: read.cards, mirrorLookup: { id, sessionID in
                do {
                    return try await Self.phoneCard(id, sessionID: sessionID, root: root, lifeID: lifeID)
                } catch {
                    throw DeviceSyncError.underlying(message: "The saved request in the other conversation could not be read.")
                }
            }).messages
        return page
    }

    @concurrent public nonisolated func list() async throws -> [NativeAgentShared.ChatSession] {
        let sessions = try await sessionIdentities()
        await letGoOfPast()
        let projections = try await openingLines.prepareProjections(sessions)
        try Task.checkCancellation()
        let sources = sessions.map { session in
            let opening = projections[session.id]
            if opening?.issue != nil { return ChatShellConversationRow.TitleSource(text: session.title) }
            return ChatShellConversationRow.titleSource(for: session, openingLine: opening?.line)
        }
        let automated = zip(sessions, sources).compactMap { session, source in
            source.automated?.input(key: session.id, opening: source.text)
        }
        let face = await presentation.prepareSnapshot("conversations", input: .object([
            "kind": .string("conversations"), "rows": .array(automated)
        ]))
        try Task.checkCancellation()
        let projected = Dictionary((face.face?.sections.flatMap(\.rows) ?? []).map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return zip(sessions, sources).map { session, source in
            var resolved = session
            if let automation = source.automated {
                if face.status != .ready { resolved.displayTitle = "Conversation " + face.status.rawValue }
                else if let title = projected[session.id] {
                    if case .standing = automation { resolved.displayTitle = ChatShellConversationRow.clamp(title) }
                    else { resolved.displayTitle = title }
                } else { resolved.displayTitle = "Conversation unavailable: unbound title" }
            } else { resolved.displayTitle = source.text }
            resolved.isWorkingConversation = ChatShellConversationRow.isWorking(session)
            return resolved
        }
    }
    @concurrent public nonisolated func listArchived() async throws -> [NativeAgentShared.ChatSession] {
        let url = DataRootPaths.chatSessionIndex(in: dataRoot)
        return try await DurableFiles.withFileLock(url) {
            let hot = Set(try ChatSessionIndexFile.loadObjectRowsForMutation(at: url).compactMap { row -> String? in
                guard case .string(let id)? = row["id"], row["archived"] != .bool(true) else { return nil }
                return id
            })
            var newest: [String: NativeAgentShared.ChatSession] = [:]
            for row in try ChatSessionRetention.archiveIndexRows(dataRoot: self.dataRoot) {
                let session = try NativeAgentShared.ChatSession(row: row)
                if !hot.contains(session.id) { newest[session.id] = session }
            }
            return Array(newest.values)
        }
    }
    public nonisolated func loadMessages(sessionId: String, cached: Bool = false) async throws -> [ChatMessage] {
        try await loadTranscript(sessionId: sessionId, cached: cached).messages
    }
    public nonisolated func savedMessage(_ id: String, in sessionId: String) async throws -> ChatMessage? {
        try await savedMessages(in: sessionId) { $0.savedMessageID == id }.first
    }
    typealias LaidRow = (row: SessionHistoryPromptRenderer.Renderable, sender: String?, metadata: [String: JSONValue])

    @concurrent nonisolated func laidRow(_ id: String, in sessionId: String, phone: Bool = false) async throws -> LaidRow? {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return nil }
        let root = dataRoot
        let rows = try await checkedTranscript(safeSessionId, cached: true).messages
        let found: HistoryChatMessage?
        if phone {
            let matches = rows.filter { row in
                guard let message = row.savedMessageID else { return false }
                return (UUID(uuidString: message) ?? TranscriptMessageID.derived(message)).uuidString == id
            }
            found = matches.count == 1 ? matches.first : nil
        } else { found = rows.last { $0.savedMessageID == id } }
        guard let message = found, let row = try SessionHistoryPromptRenderer.renderable(message, dataRoot: root) else { return nil }
        let saved = try message.extras?.objectValue ?? [:]
        let sender = row.role == "user" ? ChatTranscriptEvidenceRendering.recordedOriginLabel(saved, role: row.role,
            names: ChatTranscriptEvidenceRendering.contactNames(dataRoot: root)) : nil
        return (row, sender, saved["metadata"]?.objectValue ?? [:])
    }
    @concurrent nonisolated func savedMessages(in sessionId: String, where chosen: @Sendable (HistoryChatMessage) -> Bool) async throws -> [ChatMessage] {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return [] }
        return try await checkedTranscript(safeSessionId, cached: true).messages.filter(chosen).map { try Self.shown($0, from: $0.extras, in: safeSessionId) }
    }
    public nonisolated func loadTranscript(sessionId: String, cached: Bool = false) async throws -> TranscriptReadout {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return .empty
        }
        return try await readTranscriptProjection(safeSessionId: safeSessionId, cached: cached)
    }
    @concurrent nonisolated internal func readTranscriptProjection(safeSessionId: String, cached: Bool,
        extent: TranscriptExtent? = nil, previous: ShownRows? = nil) async throws -> TranscriptReadout {
        let path = DataRootPaths.liveTranscript(safeSessionId, in: dataRoot)
        while true {
            try Task.checkCancellation()
            let stamp = SnapshotTailOpLog.fileStamp(path)
            let raw = try await readTranscript(safeSessionId: safeSessionId, cached: cached, extent: extent, previous: previous)
            let projection = try await prepareTranscriptProjection(raw, sessionID: safeSessionId)
            if extent == nil || SnapshotTailOpLog.fileStamp(path) == stamp { return projection }
        }
    }

    @concurrent public nonisolated func wholeTranscript(sessionID: String, cached: Bool = true) async throws
        -> (saved: TranscriptReadout, rows: [ChatMessage]) {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else { throw CocoaError(.fileReadInvalidFileName) }
        let raw = try await readTranscript(safeSessionId: id, cached: cached)
        let saved = try await prepareTranscriptProjection(raw, sessionID: id)
        var live = await liveRows(for: id)
        return (saved, Self.projectedRows(saved.messages, live: &live))
    }

    @concurrent public nonisolated func chatPage(sessionID: String) async throws -> (count: Int, changed: [String], cards: TranscriptReadout) {
        let (saved, rows) = try await wholeTranscript(sessionID: sessionID, cached: false)
        let tools = rows.filter { $0.role == "tool" }
        let sends: [String: String]? = tools.contains(where: AgentMessageStanding.mentionsSend)
            ? try? AgentMessageStanding.words(in: sessionID, root: dataRoot) : [:]
        let changed = tools.flatMap { message in
            TranscriptRowFace.read(message, sendWord: { id in
                guard let sends else { return "I can’t read the current status" }
                return sends[id]
            }).changes ?? []
        }.map(\.line)
        return (rows.count, changed, saved)
    }

    @concurrent nonisolated func prepareTranscriptProjection(
        _ raw: TranscriptReadout, sessionID: String,
        collapsedCards: InlineInteractionCoordinator.CollapsedCards? = nil,
        mirrorLookup: (@Sendable (String, String) async throws -> InlineInteraction?)? = nil
    ) async throws -> TranscriptReadout {
        var projection = raw
        let cards = try await InlineCards.cardsByRow(
            projection.interactions, messages: projection.messages, sessionID: sessionID, dataRoot: dataRoot, coordinator: interactionCoordinator,
            collapsedCards: collapsedCards, mirrorLookup: mirrorLookup)
        for index in projection.messages.indices {
            projection.messages[index].inlineCards = cards.cardsByRow[projection.messages[index].id] ?? []
        }
        projection.cardsHeading = cards.heading
        return projection
    }
    nonisolated func checkedTranscript(_ safeSessionId: String, cached: Bool, extent: TranscriptExtent? = nil,
                                               taking: StandingTranscript.Taking? = nil) async throws
        -> (messages: [HistoryChatMessage], stats: SessionHistoryReadStats, cacheHit: Bool) {
        let reader = SessionHistoryReader(dataRoot: dataRoot)
        var path = try reader.transcriptPath(for: safeSessionId, transcriptURL: nil)
        if SnapshotTailOpLog.fileStamp(path) == .absent,
           let archived = try ArchivedConversations.now(dataRoot: dataRoot).transcripts.files[safeSessionId]?.first {
            path = try reader.transcriptPath(for: safeSessionId, transcriptURL: archived)
        }
        let read: StandingTranscripts.Reading
        if let extent {
            read = try StandingTranscripts.end(safeSessionId, at: path, newest: 0, taking: taking) { end in
                let messages = end.lines.compactMap(\.message)
                var demand = extent
                demand.locate(in: messages)
                return demand.covered(by: messages.count)
            }
        } else { read = try await StandingTranscripts.now(safeSessionId, at: path, keeping: cached, taking: taking) }
        let history = read.value?.evidence(bytesRead: read.brought?.bytes ?? 0)
            ?? SessionHistoryReadResult(messages: [], stats: .init(mode: "missing"))
        if history.stats.mode == "missing" {
            let index = DataRootPaths.chatSessionIndex(in: dataRoot)
            let declaredEmpty = try await DurableFiles.withFileLock(index) {
                try ChatSessionIndexFile.loadObjectRowsForMutation(at: index).contains {
                    $0["id"] == .string(safeSessionId) && $0["messageCount"] == .int(0)
                }
            }
            guard declaredEmpty else {
                throw NSError(domain: "NativeAgent.ChatHistory", code: 404, userInfo: [
                    NSLocalizedDescriptionKey: "The conversation's message file is missing and its index does not declare an empty chat. Restore the file."
                ])
            }
        }
        return (history.messages, history.stats, read.brought == nil)
    }

    nonisolated static func shown(_ saved: HistoryChatMessage, from value: JSONValue?, in sessionId: String) throws -> ChatMessage {
        guard case .object(let row)? = value else {
            throw NSError(domain: "NativeAgent.ChatHistory", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "A saved message has no source row. Repair the transcript before displaying unverifiable history."
            ])
        }
        var message = try ChatMessage(row: row)
        message.sessionId = sessionId
        message.id = saved.row.line.id
        message.runId = saved.savedRunID
        message.source = saved.row.savedSource
        message.content = saved.content
        if !saved.timestamp.isEmpty { message.createdAt = saved.timestamp }
        return message
    }

    struct ShownRows: Sendable {
        let messages: [ChatMessage]
        let places: [UInt64: Int]
    }

    private final class FreshRows: Sendable {
        private let shown = Mutex<[UInt64: ChatMessage]>([:])

        func take(_ mark: UInt64, limit: Int?, make: () throws -> ChatMessage) {
            if let limit, shown.withLock({ $0.count >= limit }) { return }
            guard let message = try? make() else { return }
            shown.withLock { rows in
                if rows.count < (limit ?? Int.max) { rows[mark] = message }
            }
        }

        func message(_ mark: UInt64) -> ChatMessage? { shown.withLock { $0[mark] } }
    }

    @concurrent nonisolated func readTranscript(safeSessionId: String, cached: Bool = true, extent: TranscriptExtent? = nil, previous: ShownRows? = nil) async throws -> TranscriptReadout {
        let lifeID = try DataRootLife.current(in: dataRoot)
        let fresh = FreshRows()
        let taking: StandingTranscript.Taking = { row, value in
            fresh.take(row.mark, limit: extent?.rows) {
                try Self.shown(row, from: row.row.bound(value), in: safeSessionId)
            }
        }
        let (checked, stats, cacheHit) = try await checkedTranscript(safeSessionId, cached: cached, extent: extent, taking: taking)
        var demand = extent
        demand?.locate(in: checked)
        guard !stats.truncated || demand?.covered(by: checked.count) == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let rows = Array(checked.suffix(demand?.rows ?? checked.count))
        let read = try rows.inParallel { row -> ChatMessage? in
            if let previous, let place = previous.places[row.mark] { return previous.messages[place] }
            if let message = fresh.message(row.mark) { return message }
            let saved = try row.passing()
            return try? Self.shown(row, from: saved, in: safeSessionId)
        }
        let messages = read.compactMap { $0 }
        var projection = TranscriptReadout(messages: messages)
        if previous != nil {
            var place = 0
            for index in read.indices where read[index] != nil {
                projection.places[rows[index].mark] = place
                place += 1
            }
        }
        let unread = [stats.rowsSinceUnread.map { rows.count - $0 }, read.lastIndex { $0 == nil }].compactMap { $0 }.max()
        if let unread, unread >= 0 { projection.gap = TranscriptGap(after: read[..<unread].compactMap { $0 }.last?.id) }
        projection.isComplete = !stats.truncated && rows.count == checked.count
        ModuleLog.app("[transcript-read] session=%@ scope=%@ cache=%@ bytes=%lld source=%lld rows=%ld unread=%ld", safeSessionId,
            projection.isComplete ? "complete" : "tail", cacheHit ? "hit" : "miss",
            cacheHit ? Int64(0) : stats.bytesRead, stats.sourceBytes, messages.count,
            stats.malformedRowCount + stats.invalidShapeRowCount + rows.count - messages.count)
        projection.interactions = InlineInteractionCoordinator.interactionsByRow(in: try rows.filter(\.isCard).compactMap { try $0.extras },
            lifeID: lifeID)
        return projection
    }
}
