import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `MemoryStorage+Searchable.swift` | `MemorySearchable`: everything the user can look through (kept memories, waiting and let-go proposals, learned choices) as identifiers, folded words, dates and pins, held until a commit touches what the Memories page reads; its revision is of what it holds, and a part that could not be read is named and read again next time |

public struct MemorySearchable: Sendable {
    public enum Part: String, Sendable, Hashable { case kept, proposals, choices }
    public enum Kind: Sendable, Hashable { case kept, waiting, letGo, choice }

    public struct Entry: Sendable {
        public let kind: Kind
        public let id: String
        public let words: String
        public let at: Double
        public let pinned: Bool
        let starts: String?

        public func isHeld(at now: Date) -> Bool { MemoryRecallScoring.hasStarted(validFrom: starts, at: now) }
    }

    public let entries: [Entry]
    public let unread: [Part: String]
    public let revision: String

    public static let comparison: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    public static func folded(_ text: String) -> String {
        text.folding(options: comparison, locale: .current)
    }
}

extension MemoryStorage {
    public func searchable() async throws -> MemorySearchable {
        if searchWatch == nil {
            searchWatch = DatabaseRegionObservation(tracking: PageProjection.memories.regions).start(in: dbPool,
                onError: { [weak self] _ in self?.searchChanges.withLock { $0 = nil } },
                onChange: { [weak self] _ in self?.searchChanges.withLock { count in count = count.map { $0 + 1 } } })
        }
        let changes = searchChanges.withLock { $0 }
        if let held = searchHeld, let changes, held.changes == changes { return held.value }
        let read = try await searchRead.read {
            try await readSearchable()
        } publish: { value in
            searchHeld = changes.flatMap { value.unread.isEmpty ? (changes: $0, value: value) : nil }
        }
        return read
    }

    private func readSearchable() async throws -> MemorySearchable {
        var entries: [MemorySearchable.Entry] = [], unread: [MemorySearchable.Part: String] = [:]
        var hasher = Hasher()
        func take(_ found: [(entry: MemorySearchable.Entry, shown: [String?])]) {
            for (entry, shown) in found {
                hasher.combine(entry.kind)
                hasher.combine(entry.id)
                hasher.combine(entry.pinned)
                hasher.combine(shown)
                entries.append(entry)
            }
        }
        do { take(try await searchableMemories()) }
        catch is CancellationError { throw CancellationError() }
        catch { unread[.kept] = error.localizedDescription }
        do { take(try await searchableProposals()) }
        catch is CancellationError { throw CancellationError() }
        catch { unread[.proposals] = error.localizedDescription }
        do {
            take(try presentationMemories().map { choice -> (entry: MemorySearchable.Entry, shown: [String?]) in
                let text = choice.title + " " + choice.detail
                return (.init(kind: .choice, id: choice.id, words: MemorySearchable.folded(text), at: 0, pinned: false, starts: nil), [text])
            })
        }
        catch is CancellationError { throw CancellationError() }
        catch { unread[.choices] = error.localizedDescription }
        hasher.combine(unread)
        return MemorySearchable(entries: entries, unread: unread, revision: String(hasher.finalize()))
    }

    private func searchableMemories() async throws -> [(entry: MemorySearchable.Entry, shown: [String?])] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, content, lifecycle, updated_at, valid_from,
                       CASE WHEN json_type(metadata_json, '$.\(MemoryLimit.key)') = 'object'
                            THEN json_extract(metadata_json, '$.\(MemoryLimit.key)') END AS concession,
                       json_extract(metadata_json, '$.pinned') = 1 AS pinned,
                       COALESCE(julianday(updated_at), julianday(created_at), 0) AS at
                FROM memories WHERE status = 'active'
                  AND (lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL) OR lifecycle = '\(MemoryLifecycle.graduated)')
                """).map { row -> (entry: MemorySearchable.Entry, shown: [String?]) in
                    let content: String = try row.decode(forColumn: "content")
                    let limit = try Self.decodeMetadata(row.decode(forColumn: "concession"))
                    let words = MemoryLimit.wording(content, limit: limit)
                    let pinned: Bool? = try row.decode(forColumn: "pinned")
                    return (.init(kind: .kept, id: try row.decode(forColumn: "id"), words: MemorySearchable.folded(words),
                                  at: try row.decode(forColumn: "at"), pinned: pinned == true, starts: try row.decode(forColumn: "valid_from")),
                            [words, try row.decode(forColumn: "lifecycle"), try row.decode(forColumn: "updated_at")])
                }
        }
    }

    private func searchableProposals() async throws -> [(entry: MemorySearchable.Entry, shown: [String?])] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, content, status, metadata_json, COALESCE(julianday(staged_at), 0) AS at
                FROM proposals WHERE status IN ('pending', 'rejected') AND \(Self.visibleProposalSQL)
                """).compactMap { row -> (entry: MemorySearchable.Entry, shown: [String?])? in
                    let content: String = try row.decode(forColumn: "content")
                    let status: String = try row.decode(forColumn: "status")
                    let waits = status == "pending"
                    let metadata = try Self.decodeMetadata(row.decode(forColumn: "metadata_json"))
                    if waits, !MemoryStore.awaitsReview(content: content, metadata: metadata) { return nil }
                    let words = MemoryLimit.wording(content, metadata: metadata)
                    return (.init(kind: waits ? .waiting : .letGo, id: try row.decode(forColumn: "id"), words: MemorySearchable.folded(words),
                                  at: try row.decode(forColumn: "at"), pinned: false, starts: nil), [words])
                }
        }
    }

    public func proposals(ids: [String]) async throws -> [StoredProposal] {
        guard !ids.isEmpty else { return [] }
        return try await dbPool.read { db in
            let keys = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
            return try Row.fetchAll(db, sql: "SELECT * FROM proposals WHERE id IN (SELECT value FROM json_each(?)) AND \(Self.visibleProposalSQL)",
                                    arguments: [keys]).map(Self.decodeProposal)
        }
    }
}
