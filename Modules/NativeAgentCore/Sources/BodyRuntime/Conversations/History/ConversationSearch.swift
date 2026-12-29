import Foundation
import GRDB
import SenseCore
import NativeAgentCore
@_exported import NativeAgentShared
import MindCore
import PersistenceCore
// Blueprint: | `ConversationSearch.swift` | Saved results, visible words for Find, and Mac palette passages streamed from the history index |

extension TranscriptsFacade {
    public func refreshSavedSearch(bots: BotRunnerScheduler, memory: MemoryFacade) async {
        _ = await savedSearchRead.read({
        var failures: [String] = []
        var botReplies: [(BotsShelfRecord, ShelfEntry)]?
        var memories: [MindCore.MemoryRecord]?
        do {
            let timing = try await bots.effectiveSchedule()
            let root = dataRoot
            let records = try await Task.detached(priority: .utility) {
                try BotsShelfRecord.read(root: root, timing: timing)
            }.value
            let replies = records.flatMap { record in
                record.sortedEntries.filter { !$0.actualReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    .map { (record, $0) }
            }.sorted { $0.1.runAt > $1.1.runAt }
            botReplies = Array(replies.prefix(40))
        } catch {
            failures.append(UserFacingError.message(error, action: "read saved bot replies"))
        }
        do {
            memories = try await memory.activeMemories()
        } catch {
            failures.append(UserFacingError.message(error, action: "read saved memories"))
        }
        return (botReplies, memories, failures)
        }, publish: { botReplies, memories, failures in
        if let botReplies { savedBotReplies = botReplies }
        if let memories { savedMemories = memories }
        savedSearchError = failures.isEmpty ? nil
            : (failures + ["Saved results may be out of date."]).joined(separator: " ")
        })
    }
}

extension ChatHistoryIndex {
    public struct PaletteHit: Sendable {
        public let sessionID: String
        public let messageID: String
        public let snippet: String
        public let date: String
        public let archive: DocumentSubject.ArchivedPassage?
    }

    @concurrent public func palette(_ query: String, sessions: [NativeAgentShared.ChatSession],
                                   first: @Sendable ([PaletteHit]) -> Void) async throws
        -> (hits: [PaletteHit], additional: Int, failures: Set<String>) {
        guard let words = FindWords(query) else { return ([], 0, []) }
        let catalog = try ChatSessionRetention.archiveTranscriptCatalog(dataRoot: dataRoot)
        let live = Set(sessions.filter { $0.archived != true }.map(\.id))
        let known = Set(sessions.map(\.id))
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, archived: catalog.files)
            .filter { known.contains($0.0) || catalog.files[$0.0]?.contains($0.1) == true }
        let picture = try self.snapshot(of: files.map(\.1))
        var failures = catalog.unavailableSessionIDs
        for (id, file) in files where picture.read[file] == nil { failures.insert(id) }
        let present = Set(files.map(\.0))
        for session in sessions where (session.messageCount ?? 0) > 0 && !present.contains(session.id) { failures.insert(session.id) }
        var hits: [PaletteHit] = []
        var additional = 0
        try picture.reading { db in
            let statement = try db.cachedStatement(sql: """
                SELECT h.ending, l.hash, l.message_id, l.timestamp, l.shape, l.valid, coalesce(l.visible, l.raw_content, '') AS words
                FROM held h JOIN line l ON l.number = h.line WHERE h.file = ? AND l.said = 1 ORDER BY h.ending DESC
                """)
            var seen: [String: Set<String>] = [:]
            for (id, file) in files {
                try Task.checkCancellation()
                guard let manifest = picture.read[file] else { continue }
                let archived = !live.contains(id) || catalog.files[id]?.contains(file) == true
                let transcript = archived ? SHA256Hex.of(utf8: key(file)) : nil
                let cursor = try Row.fetchCursor(statement, arguments: [manifest.file])
                while let row = try cursor.next() {
                    try Task.checkCancellation()
                    guard row["valid"] as Bool, row["shape"] as Int == 2, let message = row["message_id"] as String? else {
                        failures.insert(id)
                        continue
                    }
                    guard seen[id, default: []].insert(message).inserted else { continue }
                    let text: String = row["words"]
                    guard let found = words.first(in: text), let range = Range(found, in: text) else { continue }
                    guard hits.count < PaletteRanking.shownAtOnce else { additional += 1; continue }
                    let archive = transcript.map {
                        DocumentSubject.ArchivedPassage(session: id, message: message, transcript: $0,
                            ending: row["ending"], hash: SHA256Hex.encode(row["hash"] as Data))
                    }
                    hits.append(PaletteHit(sessionID: id, messageID: message, snippet: Self.snippet(text, around: range),
                                           date: row["timestamp"] ?? "", archive: archive))
                    if hits.count == PaletteRanking.shownAtOnce { first(hits) }
                }
            }
        }
        return (hits, additional, failures)
    }

    func archivedPassage(_ passage: DocumentSubject.ArchivedPassage) throws -> String {
        let archive = try ChatSessionRetention.archivedTranscripts(dataRoot: dataRoot)
        let files = try ChatSessionRetention.transcriptFiles(dataRoot: dataRoot, sessionId: passage.session, archived: archive)
        let missing = SessionTranscriptError(errorDescription: "I couldn't read that archived message. Try searching again.")
        guard let file = files.first(where: { SHA256Hex.of(utf8: key($0.1)) == passage.transcript })?.1 else { throw missing }
        let picture = try self.snapshot(of: [file])
        guard let manifest = picture.read[file], let held = manifest.rows.first(where: { $0.ending == passage.ending }),
              let number = held.line, let group = HistoryExchange(manifest, opening: held.opening ?? held.ending)[number] else { throw missing }
        let lines = try picture.reading { db in
            let read = try db.cachedStatement(sql: """
                SELECT message_id, hash, role, timestamp, display_prefix, coalesce(visible, raw_content, '') AS words
                FROM line WHERE number = ? AND said = 1 AND valid = 1 AND shape = 2
                """)
            return try ([number] + group.lines.filter { $0 != number }).compactMap { line -> String? in
                guard let row = try Row.fetchOne(read, arguments: [line]), let text = row["words"] as String?, !text.isEmpty else {
                    if line == number { throw missing }
                    return nil
                }
                if line == number {
                    guard row["message_id"] as String? == passage.message, SHA256Hex.encode(row["hash"] as Data) == passage.hash else { throw missing }
                }
                let role: String = row["role"], at: String = row["timestamp"] ?? "", prefix: String = row["display_prefix"]
                return role.capitalized + " · " + at + "\n" + prefix + text
            }
        }
        let status = group.incomplete == true ? "\n\nI have no complete reply on record." : ""
        return lines.joined(separator: "\n\n") + status
    }

    private static func snippet(_ text: String, around range: Range<String.Index>) -> String {
        var start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        if start != text.startIndex, let space = text[start..<range.lowerBound].firstIndex(of: " ") {
            start = text.index(after: space)
        }
        let flat = text[start...].prefix(160).split(whereSeparator: \.isNewline).joined(separator: " ")
        return (start == text.startIndex ? "" : "…") + TodayWords.line(flat, limit: 90)
    }
}

extension TranscriptSearch {
    public static func documents(from messages: [ChatMessage]) -> [TranscriptSearchDocument] {
        messages.enumerated().compactMap { ordinal, message in
            document(from: message, ordinal: ordinal)
        }
    }

    public static func document(from message: ChatMessage, ordinal: Int) -> TranscriptSearchDocument? {
        let role = message.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard role != "tool" else { return nil }
        guard !(role == "system" && message.content.hasPrefix("[tool:")) else { return nil }
        let visible = visibleText(of: message)
        guard !visible.isEmpty else { return nil }
        return TranscriptSearchDocument(
            messageID: message.id,
            ordinal: ordinal,
            content: visible
        )
    }

    public static func visibleText(of message: ChatMessage) -> String {
        let content = message.content
        let bridged = ChatShellConversationRow.isBridgeRouted(message.metadata?.origin)
        let role = message.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let origin = message.metadata?.origin
        if role == "user", let body = FramedReply.read(content, bounds: message.metadata?.replyBody, surface: origin?.surface,
                                                      agent: origin?.agent, authored: origin?.authored, replyTo: origin?.replyTo) {
            return body.value
        }
        if role == "user", bridged, ChatShellEnvelope.isEnvelope(content, envelope: message.metadata?.envelope) {
            return DelegatedReplyEnvelope(content).reply
        }
        guard bridged, ChatShellConversationRow.hasBridgePrefix(content) else { return content }
        return ChatShellConversationRow.stripBridgePrefix(content)
    }

}
