import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore

// Blueprint: | `SessionConversation.swift` | `SessionConversation`: Conversation kind, helper and name lookup in the live and archived indexes |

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

    public func isHelper(_ sessionID: String?) -> Bool {
        sessionID.map { helperSessions.contains($0) } ?? false
    }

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

    package static func commandTitle(_ stored: String) -> String {
        BridgeRoutingPrefix.stripping(stored)
    }

    package static func titled<Row>(_ name: String, in rows: [Row], identity: (Row) -> (String?, String?, Bool)) -> [Row] {
        var seen = Set<String>()
        return rows.filter { row in
            let (id, title, archived) = identity(row)
            guard !archived, let title, !name.isEmpty,
                  commandTitle(title).caseInsensitiveCompare(name) == .orderedSame || title.caseInsensitiveCompare(name) == .orderedSame
            else { return false }
            return id.map { seen.insert($0).inserted } ?? true
        }
    }

    package static func titled(_ name: String, in rows: [[String: JSONValue]]) -> [[String: JSONValue]] {
        titled(name, in: rows) { ($0["id"]?.stringValue, $0["title"]?.stringValue, $0["archived"] == .bool(true)) }
    }

    package static func ambiguousTitle(_ count: Int) -> String {
        "\(count) conversations share that title; pass the session_id instead (chat.list lists them)."
    }

    package static func checkedRow(_ id: String, dataRoot: URL, matchingTitle: Bool = false) throws -> [String: JSONValue]? {
        let hot = try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot))
        if let row = hot.byID[id] { return row }
        if let row = try ArchivedConversations.now(dataRoot: dataRoot).latest[id] { return row }
        guard matchingTitle else { return nil }
        let named = titled(id, in: hot.rows)
        guard named.count <= 1 else { throw ToolFailureError(ambiguousTitle(named.count), effects: .none, code: "ambiguous_title") }
        return named.first
    }

    public static func kind(_ session: ChatSession) -> ChatThreadKind {
        kind(threadKind: session.threadKind, source: session.source, sourceKey: session.sourceKey)
    }

    public static func kind(threadKind: String?, source: String?, sourceKey: String? = nil) -> ChatThreadKind {
        if let declared = ChatThreadKind.creatorDeclaration(source: source, sourceKey: sourceKey) { return declared }
        if let recorded = ChatThreadKind.parse(threadKind), recorded != .unclassified { return recorded }
        return source.map(ChatThreadKind.inferred(fromSource:)) ?? .unclassified
    }

    public static func kind(_ sessionID: String?, dataRoot: URL = defaultDataRoot(), includingArchived: Bool = false) -> ChatThreadKind? {
        try? checkedKind(sessionID, dataRoot: dataRoot, includingArchived: includingArchived)
    }

    package static func personLink(_ sessionID: String?, dataRoot: URL) -> String? {
        guard let sessionID, let talks = try? Self(dataRoot: dataRoot), talks.kind(sessionID)?.isPersonConversation == true,
              !talks.isHelper(sessionID) else { return nil }
        return "chat:" + sessionID
    }

    private static func checkedHotIndex(_ dataRoot: URL) throws -> SessionConversation {
        try ChatSessionIndexFile.snapshot(at: DataRootPaths.chatSessionIndex(in: dataRoot)).sessionConversation
    }

    private static func checkedArchivedIndex(_ dataRoot: URL) throws -> SessionConversation {
        try ArchivedConversations.now(dataRoot: dataRoot).conversations
    }

    public static func declare(_ sessionID: String, kind: ChatThreadKind, title: String, source: String,
                               dataRoot: URL, createIfMissing: Bool = true, workOpening: ChatSession.WorkOpening? = nil) async throws {
        let path = DataRootPaths.chatSessionIndex(in: dataRoot)
        try await ChatSessionIndexFile.mutate(at: path) { rows in
            if let index = rows.firstIndex(where: { $0["id"] == .string(sessionID) }) {
                rows[index]["threadKind"] = .string(kind.rawValue)
                if createIfMissing { rows[index]["source"] = .string(source) }
            } else if createIfMissing {
                var row: [String: JSONValue] = [
                    "id": .string(sessionID), "title": .string(title), "source": .string(source), "threadKind": .string(kind.rawValue),
                    "createdAt": .string(NativeTimestampFormat.fractionalZulu(Date())), "archived": .bool(false),
                    "messageCount": .int(0), ChatSessionIndexFile.transcriptGenerationKey: .int(0)
                ]
                if let workOpening { row["workOpening"] = try JSONValue.fromEncodable(workOpening) }
                rows.append(row)
            }
        }
    }
}
