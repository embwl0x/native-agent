import Synchronization
import Foundation
import NativeAgentShared
import PersistenceCore

// Blueprint: | `SessionConversation.swift` | `SessionConversation`: Row-backed kind and stamped index reads |

/// A session's row says whose conversation it is. IDs are locators only. Reuse a loaded index for batch reads; this value owns no storage.
public struct SessionConversation: Sendable {
    private let kinds: [String: ChatThreadKind]
    private let helperSessions: Set<String>

    private init(kinds: [String: ChatThreadKind], helperSessions: Set<String>) {
        self.kinds = kinds
        self.helperSessions = helperSessions
    }

    public init(sessions: [ChatSession]) {
        kinds = sessions.reduce(into: [:]) { $0[$1.id] = Self.kind($1) }
        helperSessions = Set(sessions.filter { $0.helperID != nil }.map(\.id))
    }

    public init(dataRoot: URL, includingArchived: Bool = false) throws {
        let hot = try Self.checkedHotIndex(dataRoot)
        guard includingArchived else {
            self = hot
            return
        }
        let cold = try Self.checkedArchivedIndex(dataRoot)
        self.init(
            kinds: cold.kinds.merging(hot.kinds) { _, newer in newer },
            helperSessions: cold.helperSessions.subtracting(hot.kinds.keys).union(hot.helperSessions)
        )
    }

    /// Reuse a raw index already read by a transcript transaction.
    public init(rows: [[String: JSONValue]]) {
        let helpers = rows.reduce(into: [String: Bool]()) { result, row in
            guard case .string(let id)? = row["id"] else { return }
            let hasOwner: Bool = if case .string? = row["helperID"] { true } else { false }
            result[id] = hasOwner
        }
        helperSessions = Set(helpers.filter { $0.value }.keys)
        kinds = rows.reduce(into: [:]) { result, row in
            guard case .string(let id)? = row["id"] else { return }
            result[id] = Self.kind(threadKind: row["threadKind"]?.stringValue, source: row["source"]?.stringValue, sourceKey: row["sourceKey"]?.stringValue)
        }
    }

    public func kind(_ sessionID: String?) -> ChatThreadKind? {
        sessionID.flatMap { kinds[$0] }
    }

    /// Read the helper creator's recorded owner; conversation kind alone cannot identify which helper owns it.
    public func isHelper(_ sessionID: String?) -> Bool {
        sessionID.map { helperSessions.contains($0) } ?? false
    }

    /// Admission must distinguish a checked missing row from unavailable ownership.
    public static func checkedIsHelper(_ sessionID: String?, dataRoot: URL = defaultDataRoot(), includingArchived: Bool = false) throws -> Bool {
        guard let sessionID else { return false }
        let hot = try Self(dataRoot: dataRoot)
        if hot.kind(sessionID) != nil { return hot.isHelper(sessionID) }
        guard includingArchived else { return false }
        return try Self.checkedArchivedIndex(dataRoot).isHelper(sessionID)
    }

    public static func checkedKind(_ sessionID: String?, dataRoot: URL = defaultDataRoot(), includingArchived: Bool = false) throws -> ChatThreadKind? {
        guard let sessionID else { return nil }
        let hot = try Self(dataRoot: dataRoot)
        if let kind = hot.kind(sessionID) { return kind }
        guard includingArchived else { return nil }
        return try Self.checkedArchivedIndex(dataRoot).kind(sessionID)
    }

    /// An exact locator reads the row that owns it, hot before archived; a name resolves only when one current row has that title.
    package static func checkedRow(_ id: String, dataRoot: URL, matchingTitle: Bool = false) throws -> [String: JSONValue]? {
        let hot = try ChatSessionIndexFile.snapshot(at: dataRoot.appendingPathComponent("chat/sessions.json"))
        if let row = hot.byID[id] { return row }
        if let row = try ChatSessionRetention.archiveIndexRows(dataRoot: dataRoot).last(where: { $0["id"] == .string(id) }) { return row }
        guard matchingTitle else { return nil }
        let named = hot.rows.filter { $0["title"]?.stringValue?.caseInsensitiveCompare(id) == .orderedSame }
        return named.count == 1 ? named[0] : nil
    }

    public static func kind(_ session: ChatSession) -> ChatThreadKind {
        kind(threadKind: session.threadKind, source: session.source, sourceKey: session.sourceKey)
    }

    /// Creator declarations outrank saved kind; unclassified rows require source evidence to preserve Trust and authorship.
    public static func kind(threadKind: String?, source: String?, sourceKey: String? = nil) -> ChatThreadKind {
        if let declared = ChatThreadKind.creatorDeclaration(source: source, sourceKey: sourceKey) { return declared }
        if let recorded = ChatThreadKind.parse(threadKind), recorded != .unclassified { return recorded }
        return source.map(ChatThreadKind.inferred(fromSource:)) ?? .unclassified
    }

    /// No row or an unreadable index proves no kind. Never guess from the ID.
    public static func kind(_ sessionID: String?, dataRoot: URL = defaultDataRoot(), includingArchived: Bool = false) -> ChatThreadKind? {
        guard let sessionID else { return nil }
        guard let hot = hotIndex(dataRoot) else { return nil }
        if let kind = hot.kind(sessionID) { return kind }
        guard includingArchived, let cold = archivedIndex(dataRoot) else { return nil }
        return cold.kind(sessionID)
    }

    // One-id questions run on every turn and every care event: each index is parsed once per write, keyed by its file stamp (any write moves it).
    private static let parsed = Mutex<[String: (stamp: SnapshotTailOpLog.FileStamp, value: SessionConversation)]>([:])

    private static func checkedHotIndex(_ dataRoot: URL) throws -> SessionConversation {
        try ChatSessionIndexFile.snapshot(at: dataRoot.appendingPathComponent("chat/sessions.json")).sessionConversation
    }

    private static func checkedArchivedIndex(_ dataRoot: URL) throws -> SessionConversation {
        try checkedCached(dataRoot.appendingPathComponent("chat/archive/sessions.jsonl")) { _ in
            Self(rows: try ChatSessionRetention.archiveIndexRows(dataRoot: dataRoot))
        }
    }

    private static func hotIndex(_ dataRoot: URL) -> SessionConversation? {
        do { return try checkedHotIndex(dataRoot) }
        catch { return nil }
    }

    private static func archivedIndex(_ dataRoot: URL) -> SessionConversation? {
        do { return try checkedArchivedIndex(dataRoot) }
        catch { return nil }
    }

    private static func checkedCached(_ file: URL, _ load: (URL) throws -> SessionConversation) throws -> SessionConversation {
        let key = file.standardizedFileURL.path
        let before = SnapshotTailOpLog.fileStamp(file)
        if let before, case .present = before, let hit = parsed.withLock({ $0[key] }), hit.stamp == before {
            return hit.value
        }
        if before == .absent {
            parsed.withLock { _ = $0.removeValue(forKey: key) }
        }
        let value = try load(file)
        if let before, case .present = before, before == SnapshotTailOpLog.fileStamp(file) {
            parsed.withLock { $0[key] = (before, value) }
        }
        return value
    }

    public static func declare(_ sessionID: String, kind: ChatThreadKind, title: String, source: String,
                               dataRoot: URL, createIfMissing: Bool = true) async throws {
        let path = dataRoot.appendingPathComponent("chat/sessions.json")
        try await ChatSessionIndexFile.mutate(at: path) { rows in
            if let index = rows.firstIndex(where: { $0["id"] == .string(sessionID) }) {
                rows[index]["threadKind"] = .string(kind.rawValue)
                // The session's owner (the one that mints it) names its source; another declarer only reads it.
                if createIfMissing { rows[index]["source"] = .string(source) }
            } else if createIfMissing {
                rows.append(["id": .string(sessionID), "title": .string(title), "source": .string(source),
                             "threadKind": .string(kind.rawValue),
                             "createdAt": .string(ISO8601DateFormatter().string(from: Date())),
                             "archived": .bool(false), "messageCount": .int(0),
                             ChatSessionIndexFile.transcriptGenerationKey: .int(0)])
            }
        }
    }
}
