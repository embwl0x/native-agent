import Synchronization
import Foundation
import NativeAgentCore
import Darwin
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ChatSessionIndexFile.swift` | `recordContinuityParticipant`, `recordConversationChange`: Durable index and continuity transactions |

public enum ChatSessionIndexFileError: Error, LocalizedError, Sendable, Equatable {
    case unreadable(path: String, reason: String)
    case empty(path: String)
    case malformed(path: String, reason: String)
    case expectedArray(path: String)
    case nonObjectRow(path: String, index: Int)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path, let reason):
            return "Chat session index \(Self.fileName(path)) could not be read: \(reason)"
        case .empty(let path):
            return "Chat session index \(Self.fileName(path)) is empty."
        case .malformed(let path, let reason):
            return "Chat session index \(Self.fileName(path)) is malformed JSON: \(reason)"
        case .expectedArray(let path):
            return "Chat session index \(Self.fileName(path)) must contain a JSON array."
        case .nonObjectRow(let path, let index):
            return "Chat session index \(Self.fileName(path)) contains a non-object row at index \(index)."
        }
    }

    private static func fileName(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? "chat session index" : name
    }
}

public enum ChatSessionIndexFile {
    @concurrent public static func ensureSession(
        id: String, title: String, source: String, sourceKey: String, kind: ChatThreadKind,
        dataRoot: URL, context: String,
        commitBinding: @Sendable () async throws -> Void = {}
    ) async throws {
        let path = dataRoot.appendingPathComponent("chat/sessions.json")
        try await DurableFiles.withFileLock(path) {
            var rows = try loadObjectRowsForMutation(at: path)
            if rows.contains(where: { $0["id"] == .string(id) }) {
                try await commitBinding()
                return
            }
            let now = NativeTimestampFormat.fractionalZulu(Date())
            let row = try await ChatSessionRetention.restoreArchivedRow(sessionId: id, dataRoot: dataRoot) ?? [
                "id": .string(id), "title": .string(title), "source": .string(source),
                "threadKind": .string(kind.rawValue), "sourceKey": .string(sourceKey),
                "createdAt": .string(now), "updatedAt": .string(now),
                "archived": .bool(false), "messageCount": .int(0),
                transcriptGenerationKey: .int(0),
            ]
            rows.insert(row, at: 0)
            try write(rows, to: path)
            do {
                try await commitBinding()
            } catch {
                rows.removeFirst()
                try write(rows, to: path)
                throw error
            }
            ChatSessionRetention.enforceBestEffort(dataRoot: dataRoot, rows: rows, now: Date(), context: context)
        }
    }

    @concurrent public static func mutate<T: Sendable>(
        at path: URL, _ mutation: @Sendable (inout [[String: JSONValue]]) async throws -> T
    ) async throws -> T {
        try await DurableFiles.withFileLock(path) {
            var rows = try loadObjectRowsForMutation(at: path)
            let original = rows
            let result = try await mutation(&rows)
            if rows != original { try write(rows, to: path) }
            return result
        }
    }

    public static func write(_ rows: [[String: JSONValue]], to path: URL) throws {
        try CredentialFileLock.withLock(path) {
            try DurableFiles.writeDataAtomicDurable(
                JSONValue.array(rows.map(JSONValue.object)).serializedData(pretty: true), to: path)
            let key = path.standardizedFileURL.path
            snapshotCache.withLock { $0.removeValue(forKey: key) }
        }
    }

    public struct Snapshot: Sendable {
        public let stamp: SnapshotTailOpLog.FileStamp?
        public let rows: [[String: JSONValue]]
        public let byID: [String: [String: JSONValue]]
        public let sessionConversation: SessionConversation
        private let decodedSessions = DecodedSessionsMemo()

        init(stamp: SnapshotTailOpLog.FileStamp?, rows: [[String: JSONValue]]) {
            self.stamp = stamp
            self.rows = rows
            self.byID = Dictionary(
                rows.compactMap { row in row["id"]?.stringValue.map { ($0, row) } },
                uniquingKeysWith: { first, _ in first }
            )
            self.sessionConversation = SessionConversation(rows: rows)
        }

        public func sessions() throws -> [ChatSession] {
            try decodedSessions.value { try rows.map(ChatSession.init(row:)) }
        }
    }

    private final class DecodedSessionsMemo: Sendable {
        private let cached = Mutex<[ChatSession]?>(nil)

        func value(_ build: () throws -> [ChatSession]) throws -> [ChatSession] {
            if let hit = cached.withLock({ $0 }) { return hit }
            let built = try build()
            cached.withLock { $0 = built }
            return built
        }
    }

    private static let snapshotCache = Mutex<[String: Snapshot]>([:])

    public static func snapshot(at path: URL) throws -> Snapshot {
        let key = path.standardizedFileURL.path
        let before = SnapshotTailOpLog.fileStamp(path)
        if let before, case .present = before, let hit = snapshotCache.withLock({ $0[key] }), hit.stamp == before {
            return hit
        }
        guard let rows = try readObjectRows(at: path) else { return Snapshot(stamp: .absent, rows: []) }
        let after = SnapshotTailOpLog.fileStamp(path)
        let certified: SnapshotTailOpLog.FileStamp?
        if let before, case .present = before, after == before {
            certified = before
        } else {
            certified = nil
        }
        let snap = Snapshot(stamp: certified, rows: rows)
        if let certified, case .present = certified {
            snapshotCache.withLock { entries in
                if entries.count >= 8 && entries[key] == nil, let evicted = entries.keys.first {
                    entries.removeValue(forKey: evicted)
                }
                entries[key] = snap
            }
        }
        return snap
    }

    private static let pendingSyncs = Mutex([String: Int]())

    public static func beginTranscriptIndexSync(at path: URL) {
        pendingSyncs.withLock { $0[path.standardizedFileURL.path, default: 0] += 1 }
    }

    public static func endTranscriptIndexSync(at path: URL) {
        pendingSyncs.withLock { counts in
            let key = path.standardizedFileURL.path
            if let count = counts[key], count > 1 { counts[key] = count - 1 }
            else { counts.removeValue(forKey: key) }
        }
    }

    public static func hasPendingTranscriptIndexSync(at path: URL) -> Bool {
        pendingSyncs.withLock { $0[path.standardizedFileURL.path] != nil }
    }

    public static let acknowledgedTranscriptKey = "acknowledgedTranscriptVersion"

    public static func transcriptVersion(at path: URL) -> JSONValue? {
        var info = stat()
        guard unsafe lstat(path.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return .object([
            "seconds": .int(Int64(info.st_mtimespec.tv_sec)),
            "nanoseconds": .int(Int64(info.st_mtimespec.tv_nsec)),
            "bytes": .int(info.st_size),
            "inode": .string(String(info.st_ino)),
        ])
    }

    public static func recordContinuityParticipant(
        in row: inout [String: JSONValue], participant: String?, scope: String?, messageCount: Int,
        verifiedOpening: Bool = false
    ) {
        let incoming = participant.map(JSONValue.string) ?? .null
        if row["continuityParticipant"] == nil {
            row["continuityParticipant"] = messageCount == 1 || verifiedOpening ? incoming : .null
            row["continuityScope"] = scope.map(JSONValue.string) ?? .null
        } else if row["continuityParticipant"] != incoming
                    || row["continuityScope"] != (scope.map(JSONValue.string) ?? .null) {
            row["continuityParticipant"] = .null
        }
    }
    public static func recordConversationChange(in row: inout [String: JSONValue], role: String) {
        guard ["user", "assistant"].contains(role), let generation = transcriptGeneration(in: row) else { return }
        row["lastConversationGeneration"] = .int(generation)
    }
    public static func loadObjectRowsForMutation(at path: URL) throws -> [[String: JSONValue]] {
        try readObjectRows(at: path) ?? []
    }

    package static func readSessionsReportingInvalidRows(at path: URL) throws -> (sessions: [ChatSession], hasInvalidRows: Bool) {
        guard let values = try readArray(at: path) else {
            throw ChatSessionIndexFileError.unreadable(path: path.path, reason: "The session index does not exist.")
        }
        let sessions = values.compactMap { value -> ChatSession? in
            guard case .object(let row) = value else { return nil }
            return try? ChatSession(row: row)
        }
        return (sessions, sessions.count != values.count)
    }

    private static func readObjectRows(at path: URL) throws -> [[String: JSONValue]]? {
        try readArray(at: path).map { values in
            try values.enumerated().map { index, value in
                guard case .object(let row) = value else {
                    throw ChatSessionIndexFileError.nonObjectRow(path: path.path, index: index)
                }
                return row
            }
        }
    }

    private static func readArray(at path: URL) throws -> [JSONValue]? {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch let error as CocoaError where error.isFileAbsent {
            return nil
        } catch {
            throw ChatSessionIndexFileError.unreadable(
                path: path.path,
                reason: error.localizedDescription
            )
        }

        guard data.contains(where: { !$0.isJSONWhitespace }) else {
            throw ChatSessionIndexFileError.empty(path: path.path)
        }

        let parsed: JSONValue
        do {
            parsed = try JSONValue.parse(data)
        } catch {
            throw ChatSessionIndexFileError.malformed(
                path: path.path,
                reason: error.localizedDescription
            )
        }

        guard case .array(let values) = parsed else {
            throw ChatSessionIndexFileError.expectedArray(path: path.path)
        }

        return values
    }

    package static func recordMessage(
        sessionId: String, role normalizedRole: String, source: String, sourceKey: String?, kind: ChatThreadKind?, ownedSessionID: String?,
        timestamp: String, syncedAt: String, preview: String, stamp: TranscriptRowStamp,
        title: String?, continuityParticipant: String?, continuityScope: String?,
        dataRoot: URL, messagesPath: URL, countMessages: @escaping @Sendable (URL) throws -> Int,
        clock retentionClock: @escaping @Sendable () -> Date
    ) async throws {
        let sessionsPath = dataRoot.appendingPathComponent("chat/sessions.json")
        try await DurableFiles.withFileLock(sessionsPath) {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            let needsOpeningProof = !rows.contains {
                $0["id"] == .string(sessionId) && $0["continuityParticipant"] != nil
            }
            let snapshot = try await DurableFiles.withFileLock(messagesPath) {
                let count = try countMessages(messagesPath)
                var verifiedOpening = false
                if needsOpeningProof, normalizedRole == "user", count > 1, let continuityParticipant {
                    let (transcript, report) = try await DurableFiles.readJSONLReporting(messagesPath)
                    let users = transcript.filter {
                        guard case .object(let fields) = $0 else { return false }
                        return fields["role"] == .string("user")
                    }
                    verifiedOpening = report.isClean && transcript.count == count && users.count == 1 && transcript.allSatisfy {
                        guard case .object(let fields) = $0,
                              case .string(let role)? = fields["role"],
                              case .object(let metadata)? = fields["metadata"] else { return false }
                        return ["user", "assistant"].contains(role)
                            && ConversationHistory.admitsContinuity(
                                role: role, metadata: metadata, participant: continuityParticipant,
                                source: source, scope: continuityScope)
                    }
                }
                return (count: count, version: ChatSessionIndexFile.transcriptVersion(at: messagesPath),
                        verifiedOpening: verifiedOpening)
            }
            let messageCount = snapshot.count
            let parent = sessionsPath.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            var updated: [String: JSONValue]? = nil
            var remaining: [[String: JSONValue]] = []
            for var row in rows {
                guard case .string(let id)? = row["id"], id == sessionId else {
                    remaining.append(row)
                    continue
                }
                let indexedLater: Bool = if case .int(let count)? = row["messageCount"] { count >= Int64(messageCount) } else { false }
                row["updatedAt"] = .string(syncedAt)
                ChatSessionIndexFile.bumpTranscriptGeneration(in: &row)
                row["messageCount"] = .int(Int64(messageCount))
                if !preview.isEmpty, !indexedLater { row["lastMessagePreview"] = .string(preview); row[TranscriptRowStamp.previewKey] = stamp.json }
                if let title,
                   shouldReplaceSessionTitle(row["title"]) {
                    row["title"] = .string(title)
                }
                if row["source"] == nil {
                    row["source"] = .string(source)
                }
                if row["sourceKey"] == nil, let sourceKey {
                    row["sourceKey"] = .string(sourceKey)
                }
                if normalizedRole == "user" {
                    ChatSessionIndexFile.recordContinuityParticipant(
                        in: &row, participant: continuityParticipant, scope: continuityScope, messageCount: messageCount,
                        verifiedOpening: snapshot.verifiedOpening)
                }
                if ownedSessionID == sessionId, let kind {
                    row["threadKind"] = .string(kind.rawValue)
                }
                updated = row
            }

            if updated == nil {
                var row: [String: JSONValue] = [
                    "id": .string(sessionId),
                    "title": .string(title ?? "New Chat"),
                    "source": .string(source),
                    "threadKind": .string((kind ?? ChatThreadKind.inferred(fromSource: source)).rawValue),
                    "createdAt": .string(timestamp),
                    "updatedAt": .string(syncedAt),
                    "archived": .bool(false),
                    "messageCount": .int(Int64(messageCount)),
                    "summary": .string(""),
                    ChatSessionIndexFile.transcriptGenerationKey: .int(1),
                ]
                if let sourceKey { row["sourceKey"] = .string(sourceKey) }
                if normalizedRole == "user" {
                    ChatSessionIndexFile.recordContinuityParticipant(
                        in: &row, participant: continuityParticipant, scope: continuityScope, messageCount: messageCount,
                        verifiedOpening: snapshot.verifiedOpening)
                }
                if !preview.isEmpty { row["lastMessagePreview"] = .string(preview); row[TranscriptRowStamp.previewKey] = stamp.json }
                updated = row
            }

            if var updated {
                if messageCount == 1 || updated["createdAt"] == .string(timestamp) {
                    updated["firstMessageAt"] = .string(timestamp)
                }
                let previous = updated["lastMessageAt"].flatMap { value -> Date? in
                    if case .string(let stamp) = value { return NativeTimestampFormat.parseISO8601FractionalFirst(stamp) }
                    return nil
                } ?? .distantPast
                if (NativeTimestampFormat.parseISO8601FractionalFirst(timestamp) ?? .distantPast) >= previous {
                    updated["lastMessageAt"] = .string(timestamp)
                }
                updated[ChatSessionIndexFile.acknowledgedTranscriptKey] = snapshot.version
                ChatSessionIndexFile.recordConversationChange(in: &updated, role: normalizedRole)
                remaining.insert(updated, at: 0)
            }
            try write(remaining, to: sessionsPath)
            ChatSessionRetention.enforceBestEffort(
                dataRoot: dataRoot,
                rows: remaining,
                now: retentionClock(),
                context: "ChatOrchestrationClient.syncSessionIndex"
            )
        }
    }

    package static func recordProjectionChanges(
        sessionIDs: Set<String>, dataRoot: URL
    ) async throws {
        let path = dataRoot.appendingPathComponent("chat/sessions.json")
        try await DurableFiles.withFileLock(path) {
            var rows = try loadObjectRowsForMutation(at: path)
            var changed = false
            for index in rows.indices {
                guard case .string(let id)? = rows[index]["id"], sessionIDs.contains(id) else { continue }
                changed = bumpTranscriptGeneration(in: &rows[index]) || changed
            }
            guard changed else { return }
            try write(rows, to: path)
        }
    }

    package static func recordTranscriptRewrite(
        sessionID: String, dataRoot: URL, countMessages: @escaping @Sendable (URL) throws -> Int
    ) async throws {
        let sessionsPath = dataRoot.appendingPathComponent("chat/sessions.json")
        try await DurableFiles.withFileLock(sessionsPath) {
            var rows = try loadObjectRowsForMutation(at: sessionsPath)
            guard let index = rows.firstIndex(where: { $0["id"] == .string(sessionID) }) else { return }
            bumpTranscriptGeneration(in: &rows[index])
            let messagesPath = dataRoot.appendingPathComponent("chat/messages/\(sessionID).jsonl")
            let snapshot = try await DurableFiles.withFileLock(messagesPath) {
                (count: try countMessages(messagesPath), version: transcriptVersion(at: messagesPath))
            }
            rows[index]["messageCount"] = .int(Int64(snapshot.count))
            rows[index][acknowledgedTranscriptKey] = snapshot.version
            try write(rows, to: sessionsPath)
        }
    }

    static func removeArchivedRow(
        _ row: [String: JSONValue], from rows: inout [[String: JSONValue]], at path: URL
    ) throws {
        guard let index = rows.firstIndex(of: row) else { return }
        var next = rows
        next.remove(at: index)
        try write(next, to: path)
        rows = next
    }

    private static func shouldReplaceSessionTitle(_ value: JSONValue?) -> Bool {
        guard case .string(let raw)? = value else { return true }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "New Chat"
    }

    public static let transcriptGenerationKey = "transcriptGeneration"

    public static func transcriptGeneration(in row: [String: JSONValue]) -> Int64? {
        switch row[transcriptGenerationKey] {
        case .int(let value): return value
        case .double(let value):
            let truncated = value.rounded(.towardZero)
            guard truncated >= -9_007_199_254_740_992,
                  truncated <= 9_007_199_254_740_992 else { return nil }
            return Int64(truncated)
        default: return nil
        }
    }

    @discardableResult
    public static func bumpTranscriptGeneration(in row: inout [String: JSONValue]) -> Bool {
        let current = transcriptGeneration(in: row) ?? 0
        guard current < Int64.max else { return false }
        row[transcriptGenerationKey] = .int(current + 1)
        return true
    }

    public static func isTranscriptGenerationExhausted(in row: [String: JSONValue]) -> Bool {
        transcriptGeneration(in: row) == Int64.max
    }
}

public struct ChatSessionRowError: Error, LocalizedError, Sendable, Equatable {
    public let field: String
    public var errorDescription: String? {
        "A chat session row has an unreadable \"\(field)\" field."
    }
}

public extension ChatSession {
    init(row o: [String: JSONValue]) throws {
        do {
            let row = try JSONRow(.object(o))
            self.init(
                id: try row.string("id"),
                title: try row.string("title"),
                source: try row.optionalString("source"),
                sourceKey: try row.optionalString("sourceKey"),
                createdAt: try row.string("createdAt"),
                updatedAt: try row.optionalString("updatedAt"),
                archived: try row.optionalBool("archived"),
                messageCount: try row.optionalInt("messageCount"),
                lastMessagePreview: try row.optionalString("lastMessagePreview"),
                summary: try row.optionalString("summary"),
                parentSessionId: try row.optionalString("parentSessionId"),
                rootSessionId: try row.optionalString("rootSessionId"),
                forkedAtMessageId: try row.optionalString("forkedAtMessageId"),
                projectSpaceId: try row.optionalString("projectSpaceId"),
                worktreePath: try row.optionalString("worktreePath"),
                providerId: try row.optionalString("providerId"),
                modelId: try row.optionalString("modelId"),
                transcriptGeneration: try row.optionalInt(ChatSessionIndexFile.transcriptGenerationKey)
            )
            firstMessageAt = try row.optionalString("firstMessageAt")
            lastMessageAt = try row.optionalString("lastMessageAt")
            threadKind = try row.optionalString("threadKind")
            helperID = try row.optionalString("helperID")
        } catch JSONRow.Malformed.field(let key) {
            throw ChatSessionRowError(field: key)
        }
    }
}

private extension UInt8 {
    var isJSONWhitespace: Bool {
        self == 0x20 || self == 0x09 || self == 0x0A || self == 0x0D
    }
}
