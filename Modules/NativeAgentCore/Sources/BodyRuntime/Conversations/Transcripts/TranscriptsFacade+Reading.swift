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
// Blueprint: | `TranscriptsFacade+Reading.swift` | Read Chat counts, folds and saved cards together without publishing a display or decoding thumbnails for text |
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

    @concurrent nonisolated func sessionIdentities(enforcingRetention: Bool) async throws -> [NativeAgentShared.ChatSession] {
        let dataRoot = self.dataRoot
        let url = DataRootPaths.chatSessionIndex(in: self.dataRoot)
        let rows = try await DurableFiles.withFileLock(url) {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: url)
            guard enforcingRetention else { return rows }
            return try ChatSessionRetention.enforce(dataRoot: dataRoot, rows: rows, now: Date())
        }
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
                let path = root.appendingPathComponent("chat/messages/\(safeID).jsonl")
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
        var folds: [PhoneToolFold] = []
        var tools: [Int: [ChatMessage]] = [:]
        var cards = InlineInteractionCoordinator.CollapsedCards(pairs: [], counts: [:], foldedCount: 0)
        var hasOlder = false
        var missingAnchor = false
    }

    struct PhoneToolFold: Sendable {
        let id: String
        var count = 0
        var failed = 0
        var needsYou = 0
        var selectedIDs: [String] = []
    }

    private nonisolated static let phonePositions = StampedMemo<URL, PhonePositions>(capacity: 32)

    private actor PhonePositions {
        private var count = 0
        private var damaged = 0
        private var anchors: [String: (before: Int, through: Int)] = [:]
        private var visible: [Int] = []
        private var lastReply: [String: Int] = [:]
        private var tools: [String: [Int]] = [:]
        private var groupStart: [Int: Int] = [:]
        private var groupEnd: [Int: Int] = [:]
        private var openGroup: Int?
        private var summaries: [Int: (end: Int, fold: PhoneToolFold?)] = [:]
        private var receiptTitle: String?
        private var cardIDs: [String: Int] = [:]
        private var cardRows: [Int] = []
        private var cardIndex: [Int: Int] = [:]

        func include(_ rows: [JSONValue]) throws {
            for position in count..<rows.count {
                if position.isMultiple(of: 64) { try Task.checkCancellation() }
                count += 1
                guard let row = rows[position].objectValue, let id = row["id"]?.stringValue, !id.isEmpty,
                      let role = row["role"]?.stringValue, !role.isEmpty, let content = row["content"]?.stringValue,
                      row["createdAt"]?.stringValue?.isEmpty == false,
                      ContactThread.Line.provenanceFailure(in: row, metadata: JSONValue.objectOrEmpty(row["metadata"])) == nil
                else { damaged += 1; continue }
                let metadata = row["metadata"]?.objectValue
                let before = visible.count
                let ownInput = metadata?["origin"]?.objectValue?["agent"] == .string("self")
                    && (try? ChatMessage(row: row).isAgentOwnTurnInput) == true
                if !ownInput { visible.append(position) }
                let anchor = NativeAgentEngine.phoneMessageID(id).lowercased()
                if anchors[anchor] == nil { anchors[anchor] = (before, visible.count) }
                let kind = metadata?["kind"]
                if kind == .string(InlineInteractionWire.transcriptKind) {
                    if case .string(let key)? = metadata?[InlineInteractionWire.metadataKey]?.objectValue?["id"],
                       cardIDs[key] == nil { cardIDs[key] = position }
                    cardIndex[position] = cardRows.count
                    cardRows.append(position)
                }
                guard metadata?["origin"] == nil else { openGroup = nil; continue }
                if let run = row["runId"]?.stringValue {
                    if role == "assistant" { lastReply[run] = position }
                    if role == "tool", kind == .string("tool_use") { tools[run, default: []].append(position) }
                }
                if role == "system", content.hasPrefix("[tool:") { continue }
                let mirror = kind == .string("interaction_mirror") && metadata?["interactionId"]?.stringValue != nil
                    && metadata?["interactionSessionId"]?.stringValue != nil
                if role == "tool", !mirror {
                    let start = openGroup ?? position
                    openGroup = start
                    groupStart[position] = start
                    groupEnd[start] = position + 1
                } else { openGroup = nil }
            }
            if damaged > 0 { throw TranscriptsFacade.phoneDamage(damaged) }
        }

        func mirror(_ id: String, rows: [JSONValue], lifeID: String) throws -> InlineInteraction? {
            guard let position = cardIDs[id] else { return nil }
            return try TurnRunner.checkedInlineInteraction(in: rows[position], lifeID: lifeID)
        }

        func page(_ rows: [JSONValue], sessionID: String, lifeID: String, limit: Int, beforeID: String?, throughID: String?,
                  title: String?) throws -> PhoneTranscriptPage {
            var end = visible.count
            if let anchor = (beforeID ?? throughID)?.lowercased() {
                guard let cursor = anchors[anchor] else { return .init(missingAnchor: true) }
                end = beforeID == nil ? cursor.through : cursor.before
            }
            let start = max(0, end - limit)
            var page = PhoneTranscriptPage(hasOlder: start > 0)
            var selected: [Int: [String]] = [:]
            var decoded: [Int: ChatMessage] = [:]
            func message(_ position: Int) throws -> ChatMessage {
                if let hit = decoded[position] { return hit }
                guard let fields = rows[position].objectValue else { throw CocoaError(.fileReadCorruptFile) }
                var message = try ChatMessage(row: fields)
                message.sessionId = sessionID
                decoded[position] = message
                return message
            }
            func repeatKey(_ index: Int) -> String? {
                guard cardRows.indices.contains(index),
                      let card = try? TurnRunner.checkedInlineInteraction(in: rows[cardRows[index]], lifeID: lifeID) else { return nil }
                return InlineInteractionCoordinator.answeredRepeatKey(card)
            }
            for (index, position) in visible[start..<end].enumerated() {
                let row = try message(position)
                page.messages.append(row)
                if let group = groupStart[position] { selected[group, default: []].append(row.id) }
                if let run = row.runId, lastReply[run] == position {
                    page.tools[index] = try (tools[run] ?? []).map(message)
                }
                guard let card = cardIndex[position],
                      let pair = InlineInteractionCoordinator.interactionsByRow(in: [rows[position]], lifeID: lifeID).first else { continue }
                if let key = InlineInteractionCoordinator.answeredRepeatKey(pair.interaction) {
                    if repeatKey(card + 1) == key { continue }
                    var first = card
                    while first > 0, repeatKey(first - 1) == key { first -= 1 }
                    if first < card { page.cards.counts[pair.interaction.id] = card - first + 1 }
                }
                page.cards.pairs.append(pair)
            }
            if receiptTitle != title {
                summaries.removeAll()
                receiptTitle = title
            }
            for (group, ids) in selected {
                guard let end = groupEnd[group] else { continue }
                var fold = summaries[group]?.fold
                for position in (summaries[group]?.end ?? group)..<end where groupStart[position] == group {
                    let tool = try message(position)
                    let face = TranscriptRowFace.read(tool, receiptTitle: title)
                    guard face.asks != true, face.receipt == nil else { continue }
                    if fold == nil { fold = PhoneToolFold(id: tool.id) }
                    let status = ChatShellToolSummary.status(kind: tool.metadata?.kind, ok: tool.metadata?.ok,
                        resultSummary: tool.metadata?.resultSummary, resultStatus: tool.metadata?.resultStatus,
                        interactionState: tool.metadata?.interactionState)
                    fold?.count += 1
                    if status == .failed { fold?.failed += 1 }
                    if status == .needsYou { fold?.needsYou += 1 }
                }
                summaries[group] = (end, fold)
                if var fold {
                    fold.selectedIDs = ids
                    page.folds.append(fold)
                }
            }
            return page
        }
    }

    private nonisolated static func withPhoneRows<T: Sendable>(
        sessionID: String, root: URL,
        read: @Sendable (PhonePositions, [JSONValue], JSONValue?) async throws -> T
    ) async throws -> T {
        guard NativeAgentChatSessionID.normalizedPathComponent(sessionID) == sessionID else { throw CocoaError(.fileReadInvalidFileName) }
        let path = try SessionHistoryReader(dataRoot: root).transcriptPath(for: sessionID, transcriptURL: nil)
        return try await DurableFiles.withFileLock(path) {
            guard let stamp = ContactThread.regularFileRevision(at: path) else {
                guard SnapshotTailOpLog.fileStamp(path) == .absent else { throw CocoaError(.fileReadUnknown) }
                return try await read(PhonePositions(), [], nil)
            }
            let (rows, base) = try ContactThread.lockedRows(at: path, matching: stamp)
            let positions = Self.phonePositions.value(for: path, stamps: { [base] }) { PhonePositions() }
            try await positions.include(rows)
            return try await read(positions, rows, ChatSessionIndexFile.transcriptVersion(stamp))
        }
    }

    @concurrent nonisolated func readPhoneTranscript(safeSessionId: String, limit: Int, beforeID: String?, throughID: String?,
        receiptTitle: String?) async throws -> (PhoneTranscriptPage, PhoneTranscriptRevision) {
        do {
            let root = dataRoot
            let lifeID = try DataRootLife.current(in: root)
            let index = DataRootPaths.chatSessionIndex(in: root)
            let (selection, revision) = try await Self.withPhoneRows(sessionID: safeSessionId, root: root) {
                positions, rows, version in
                guard let row = try ChatSessionIndexFile.snapshot(at: index).byID[safeSessionId] else {
                    throw DeviceSyncError.underlying(message: "The saved conversation is unavailable.")
                }
                let revision = Self.phoneRevision(row, version: version)
                guard !rows.isEmpty || row["messageCount"] == .int(0) else {
                    throw DeviceSyncError.underlying(message: "The saved conversation is empty, but the index does not confirm it.")
                }
                let page = try await positions.page(rows, sessionID: safeSessionId, lifeID: lifeID, limit: limit, beforeID: beforeID,
                                                    throughID: throughID, title: receiptTitle)
                return (page, revision)
            }
            guard !selection.messages.isEmpty else { return (selection, revision) }
            var page = selection
            page.messages = try await prepareTranscriptProjection(TranscriptReadout(messages: selection.messages),
                sessionID: safeSessionId, collapsedCards: selection.cards, mirrorLookup: { id, sessionID in
                    do {
                        return try await Self.withPhoneRows(sessionID: sessionID, root: root) { positions, rows, _ in
                            try await positions.mirror(id, rows: rows, lifeID: lifeID)
                        }
                    } catch {
                        throw DeviceSyncError.underlying(message: "The saved request in the other conversation could not be read.")
                    }
                }).messages
            return (page, revision)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as ContactThread.DamagedRows {
            throw Self.phoneDamage(error.count)
        } catch let error as DeviceSyncError {
            throw error
        } catch {
            nativeLog("[phone history] transcript read failed: %@", error.localizedDescription)
            throw DeviceSyncError.underlying(message: "The saved conversation could not be read. Its data was left unchanged.")
        }
    }

    private nonisolated static func phoneDamage(_ count: Int) -> DeviceSyncError {
        .underlying(message: "The saved conversation is unavailable (\(count) damaged rows). Repair the rejected rows to see the complete history.")
    }

    @concurrent public nonisolated func list() async throws -> [NativeAgentShared.ChatSession] {
        let sessions = try await sessionIdentities(enforcingRetention: true)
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
    public nonisolated func loadTranscript(sessionId: String, cached: Bool = false) async throws -> TranscriptReadout {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            return .empty
        }
        return try await readPublishedTranscript(safeSessionId: safeSessionId, cached: cached).projection
    }
    @concurrent nonisolated internal func readTranscriptProjection(safeSessionId: String, cached: Bool,
        extent: TranscriptExtent? = nil, deferMirrors: Bool = false) async throws -> TranscriptReadout {
        _ = await readFirstConversationReceiptTitle()
        let path = dataRoot.appendingPathComponent("chat/messages/\(safeSessionId).jsonl")
        while true {
            try Task.checkCancellation()
            let stamp = SnapshotTailOpLog.fileStamp(path)
            let raw = try await readTranscript(safeSessionId: safeSessionId, cached: cached, extent: extent)
            let projection: TranscriptReadout
            if deferMirrors, extent != nil {
                projection = try await prepareTranscriptProjection(raw, sessionID: safeSessionId, mirrorLookup: { _, _ in nil })
            } else {
                projection = try await prepareTranscriptProjection(raw, sessionID: safeSessionId)
            }
            if extent == nil || SnapshotTailOpLog.fileStamp(path) == stamp { return projection }
        }
    }

    @concurrent public nonisolated func chatPage(sessionID: String) async throws -> (count: Int, folds: [String], cards: TranscriptReadout) {
        guard let id = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else { throw CocoaError(.fileReadInvalidFileName) }
        _ = await readFirstConversationReceiptTitle()
        let raw = try await readTranscript(safeSessionId: id, cached: false)
        let saved = try await prepareTranscriptProjection(raw, sessionID: id, previews: false)
        var live = await liveRows(for: id)
        let rows = Self.projectedRows(saved.messages, live: &live)
        var folds: [String] = []
        for group in MessageGrouper.projection(for: rows) where group.isToolGroup {
            try Task.checkCancellation()
            folds.append(await prepareToolFold(group.messages))
        }
        return (rows.count, folds, saved)
    }

    @concurrent private nonisolated func prepareTranscriptProjection(
        _ raw: TranscriptReadout, sessionID: String, previews: Bool = true,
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
        if previews { return await projection.attachmentPreviews() }
        return projection
    }
    @concurrent nonisolated func readTranscript(safeSessionId: String, cached: Bool = true, extent: TranscriptExtent? = nil) async throws -> TranscriptReadout {
        let path = dataRoot.appendingPathComponent("chat/messages/\(safeSessionId).jsonl")
        let stamp = ContactThread.regularFileRevision(at: path)
        let read = try await cache.history(at: path, cached: cached, extent: extent)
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
        let checked = try history.checkedMessages()
        var demand = extent
        demand?.locate(in: checked)
        guard !history.stats.truncated || demand?.covered(by: checked.count) == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let coMessages = checked.suffix(demand?.rows ?? checked.count)
        let key = DecodedRowsKey(path: path, limit: extent == nil ? nil : coMessages.count)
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
        projection.isComplete = !history.stats.truncated && coMessages.count == checked.count
        ModuleLog.app("[transcript-read] session=%@ scope=%@ cache=%@ bytes=%lld source=%lld rows=%ld", safeSessionId,
            projection.isComplete ? "complete" : "tail", read.cacheHit ? "hit" : "miss",
            read.cacheHit ? Int64(0) : history.stats.bytesRead, history.stats.sourceBytes, messages.count)
        projection.interactions = InlineInteractionCoordinator.interactionsByRow(in: coMessages.compactMap(\.extras),
            lifeID: try DataRootLife.current(in: dataRoot))
        return projection
    }
}
