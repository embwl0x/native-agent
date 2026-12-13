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
// Blueprint: | `TranscriptsFacade+Reading.swift` | TranscriptsFacade canonical file/index reads, retention and one-revision card/attachment preparation |
extension TranscriptsFacade {
    private struct DecodedRowsKey: Hashable, Sendable {
        let path: URL
        let limit: Int?
    }

    private nonisolated static let decodedRows = StampedMemo<DecodedRowsKey, [ChatMessage]>(capacity: 32)

    @concurrent public nonisolated func readSessionIdentity(_ id: String) async throws -> NativeAgentShared.ChatSession? {
        let path = DataRootPaths.chatSessionIndex(in: dataRoot)
        return try await DurableFiles.withFileLock(path) {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: path)
            guard let row = rows.first(where: { $0["id"] == .string(id) }) else { return nil }
            return try NativeAgentShared.ChatSession(row: row)
        }
    }

    @concurrent private nonisolated func sessionRows() async throws -> [[String: JSONValue]] {
        let dataRoot = self.dataRoot
        let url = DataRootPaths.chatSessionIndex(in: self.dataRoot)
        return try await DurableFiles.withFileLock(url) {
            return try ChatSessionRetention.enforce(
                dataRoot: dataRoot,
                rows: ChatSessionIndexFile.loadObjectRowsForMutation(at: url),
                now: Date()
            )
        }
    }
    typealias PhoneTranscriptRevision = (generation: Int?, version: JSONValue?, count: JSONValue?, acknowledged: Bool)

    @concurrent nonisolated func phoneTranscriptRevisions(for ids: [String]) async throws -> [String: PhoneTranscriptRevision] {
        let root = dataRoot
        let index = DataRootPaths.chatSessionIndex(in: root)
        return try await DurableFiles.withFileLock(index) {
            let rows = try ChatSessionIndexFile.snapshot(at: index).byID
            var revisions: [String: PhoneTranscriptRevision] = [:]
            for id in ids {
                guard let safeID = NativeAgentChatSessionID.normalizedPathComponent(id), let row = rows[safeID] else { continue }
                let path = root.appendingPathComponent("chat/messages/\(safeID).jsonl")
                let version = ChatSessionIndexFile.transcriptVersion(at: path)
                let saved = row[ChatSessionIndexFile.acknowledgedTranscriptKey]
                let count = row["messageCount"]
                let declaredEmpty = count == .int(0) && (version?.objectValue?["bytes"] == .int(0)
                    || (version == nil && SnapshotTailOpLog.fileStamp(path) == .absent))
                guard declaredEmpty || (version != nil && (saved == nil || saved == version)) else { continue }
                revisions[id] = (ChatSessionIndexFile.transcriptGeneration(in: row).map { Int(clamping: $0) },
                                 version, count, saved != nil || declaredEmpty)
            }
            return revisions
        }
    }

    @concurrent nonisolated func readVersionedTranscript(safeSessionId: String) async throws
        -> (projection: TranscriptReadout, revision: PhoneTranscriptRevision) {
        guard let before = try await phoneTranscriptRevisions(for: [safeSessionId])[safeSessionId] else {
            throw DeviceSyncError.underlying(message: "The saved conversation revision is unavailable.")
        }
        var projection = try await readTranscriptProjection(safeSessionId: safeSessionId, cached: true)
        if !projection.isComplete {
            projection = try await readTranscriptProjection(safeSessionId: safeSessionId, cached: false)
        }
        guard projection.isComplete else { throw DeviceSyncError.underlying(message: "The complete chat history is unavailable.") }
        guard let after = try await phoneTranscriptRevisions(for: [safeSessionId])[safeSessionId], after == before else {
            throw DeviceSyncError.underlying(message: "This chat changed while its history was being read. Refresh it.")
        }
        if projection.messages.isEmpty, after.count != .int(0), after.generation != nil || after.count != nil {
            throw DeviceSyncError.underlying(message: "The saved conversation is empty, but the index does not confirm it.")
        }
        return (projection, after)
    }
    @concurrent public nonisolated func list() async throws -> [NativeAgentShared.ChatSession] {
        let sessions = try await sessionRows().map(NativeAgentShared.ChatSession.init(row:))
        await refreshNavigationIdentity()
        let projections = try await openingLines.prepareProjections(sessions)
        try Task.checkCancellation()
        let sources = sessions.map { session in
            if projections[session.id]?.issue != nil { return (id: session.id, source: (text: session.title, automated: false)) }
            return (id:session.id,source:ChatShellConversationRow.titleSource(for:session,openingLine:projections[session.id]?.line))
        }
        let automated = sources.filter { $0.source.automated }
        let face = await presentation.prepareSnapshot("conversations",input:.object(["kind":.string("conversations"),
            "rows":.array(automated.map { .object(["key":.string($0.id),"opening":.string($0.source.text)]) })]))
        try Task.checkCancellation()
        let projected = Dictionary((face.face?.sections.flatMap(\.rows) ?? []).map { ($0.id,$0.title) },uniquingKeysWith:{ first,_ in first })
        let titles = Dictionary(sources.map { row -> (String,String) in
            if !row.source.automated { return (row.id,row.source.text) }
            if face.status != .ready { return (row.id,"Conversation "+face.status.rawValue) }
            if let title=projected[row.id] {
                return (row.id,row.source.text.hasPrefix("Current standing instructions for ") ? ChatShellConversationRow.clamp(title) : title)
            }
            return (row.id,"Conversation unavailable: unbound title")
        },uniquingKeysWith:{ first,_ in first })
        return sessions.map { session in
            var resolved = session
            if let title = titles[session.id] { resolved.displayTitle = title }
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
    public nonisolated func loadCompleteMessages(sessionId: String) async throws -> [ChatMessage] {
        let read = try await loadTranscript(sessionId: sessionId, cached: true)
        guard read.isComplete else {
            throw NSError(domain: "NativeAgent.ChatHistory", code: 409, userInfo: [
                NSLocalizedDescriptionKey: "The complete conversation could not be read. Read it again before using its history."
            ])
        }
        return read.messages
    }
    public nonisolated func loadTranscript(sessionId: String, cached: Bool = false) async throws -> TranscriptReadout {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return .empty
        }
        return try await readPublishedTranscript(safeSessionId: safeSessionId, cached: cached).projection
    }
    @concurrent nonisolated internal func readTranscriptProjection(safeSessionId: String, cached: Bool,
        limit: Int? = nil) async throws -> TranscriptReadout {
        _ = await readFirstConversationReceiptTitle()
        var projection = try await readTranscript(safeSessionId: safeSessionId, cached: cached, limit: limit)
        let cards = try await InlineCards.cardsByRow(
            projection.interactions, messages: projection.messages, sessionID: safeSessionId, dataRoot: dataRoot, coordinator: interactionCoordinator)
        for index in projection.messages.indices {
            projection.messages[index].inlineCards = cards.cardsByRow[projection.messages[index].id] ?? []
        }
        projection.cardsHeading = cards.heading
        return await projection.attachmentPreviews()
    }
    @concurrent nonisolated func readTranscript(safeSessionId: String, cached: Bool = true, limit: Int? = nil) async throws -> TranscriptReadout {
        let path = dataRoot.appendingPathComponent("chat/messages/\(safeSessionId).jsonl")
        let stamp = ContactThread.regularFileRevision(at: path)
        let read = try await cache.history(at: path, cached: cached, limit: limit)
        let history = read.history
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
        guard history.stats.mode != "read_failed" else {
            throw NSError(
                domain: "NativeClient.ChatHistory", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The saved conversation could not be read. Its data was left unchanged."]
            )
        }
        let rejectedRows = history.stats.malformedRowCount + history.stats.invalidShapeRowCount
        guard rejectedRows == 0 else {
            throw NSError(
                domain: "NativeClient.ChatHistory", code: 2,
                userInfo: [NSLocalizedDescriptionKey: """
                    The saved conversation is unavailable (\(rejectedRows) damaged rows). Its data was left unchanged; repair the rejected rows before \
                    displaying a complete history.
                    """]
            )
        }
        let coMessages = try history.checkedMessages()
        let key = DecodedRowsKey(path: path, limit: read.cacheHit ? nil : limit)
        let messages = try Self.decodedRows.value(for: key, stamps: {
            let current = ContactThread.regularFileRevision(at: path)
            return [current == stamp && history.stats.mode != "missing" ? current : nil]
        }) {
            try coMessages.map { co -> ChatMessage in
                guard case .object(let row)? = co.extras else {
                    throw NSError(domain: "NativeAgent.ChatHistory", code: 422, userInfo: [
                        NSLocalizedDescriptionKey: "A saved message has no source row. Repair the transcript before displaying unverifiable history."
                    ])
                }
                var message = try ChatMessage(row: row)
                message.sessionId = safeSessionId
                message.content = co.content
                if !co.timestamp.isEmpty { message.createdAt = co.timestamp }
                return message
            }
        }
        var projection = TranscriptReadout(messages: messages)
        projection.isComplete = !history.stats.truncated
        ModuleLog.app("[transcript-read] session=%@ scope=%@ cache=%@ bytes=%lld source=%lld rows=%ld", safeSessionId,
            projection.isComplete ? "complete" : "tail", read.cacheHit ? "hit" : "miss",
            read.cacheHit ? Int64(0) : history.stats.bytesRead, history.stats.sourceBytes, messages.count)
        projection.interactions = InlineInteractionCoordinator.interactionsByRow(in: coMessages.compactMap(\.extras),
            lifeID: try DataRootLife.current(in: dataRoot))
        return projection
    }
}
