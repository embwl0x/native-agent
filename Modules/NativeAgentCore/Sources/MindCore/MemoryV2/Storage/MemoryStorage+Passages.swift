import Foundation
import GRDB
import Synchronization
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MemoryStorage+Passages.swift` | `MemoryPassage`, `MemoryStorage`: the expected passage count and split rule on the memory, and passage vectors owed, landed and read under the memory's own id and epoch |

package struct MemoryPassage: Sendable, Equatable {
    package let content: String
    package let text: String
    package let epoch: String
    package let vector: [Float]
}

extension MemoryStorage {
    private static let passageHolderSQL = """
        status = 'active' AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL) AND embedding IS NOT NULL AND embedding_epoch = ?
        AND (valid_to IS NULL OR memory_created_time(valid_to) > ?)
        """

    struct PassageWriter: Sendable {
        let embedder: any EmbeddingProvider
        let wake: @Sendable () -> Void
    }

    nonisolated func classifyPassages(_ memory: StoredMemory, in db: Database, converging: Bool = false) throws {
        guard memory.embedding != nil, let epoch = memory.embeddingEpoch,
              let writer = passageWriter.withLock({ $0 }),
              let hasSlices = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM memory_passages WHERE memory_id = memories.id)
                FROM memories WHERE id = ? AND \(Self.passageHolderSQL)
                  AND (passage_count IS NULL OR passage_rule IS NOT ?)
                """, arguments: [memory.id, epoch, Date().timeIntervalSince1970, MemoryPassageSplit.rule]) else { return }
        if !hasSlices, let split = writer.embedder.passages(of: memory.content), split.epoch.rawValue == epoch {
            try Self.saveCount(split.ranges.count, id: memory.id, content: memory.content, epoch: epoch, in: db)
            if split.ranges.isEmpty { return }
        }
        if !converging { db.afterNextTransaction { _ in writer.wake() } }
    }

    private static func saveCount(_ count: Int, id: String, content: String, epoch: String, in db: Database) throws {
        try db.execute(sql: """
            UPDATE memories SET passage_count = ?, passage_rule = ?
            WHERE id = ? AND content = ? AND \(passageHolderSQL)
            """, arguments: [count, MemoryPassageSplit.rule, id, content, epoch, Date().timeIntervalSince1970])
    }

    struct PassageHolder: Sendable {
        let rowID: Int64
        let id: String
        let content: String
    }

    struct ClassifiedPassages: Sendable {
        let row: PassageHolder
        let split: MemoryPassageSplit
    }

    func passagesToEmbed(_ classified: [ClassifiedPassages]) async throws -> [ClassifiedPassages] {
        guard !classified.isEmpty else { return [] }
        let (owed, removed) = try await dbPool.write { db -> ([ClassifiedPassages], [String]) in
            var owed: [ClassifiedPassages] = [], removed: [String] = []
            for item in classified {
                let row = item.row, ranges = item.split.ranges, epoch = item.split.epoch.rawValue
                try Self.saveCount(ranges.count, id: row.id, content: row.content, epoch: epoch, in: db)
                guard db.changesCount > 0 else { continue }
                let existing = try Row.fetchAll(db, sql: """
                    SELECT CAST(ordinal AS INTEGER) AS ordinal, CAST(utf8_start AS INTEGER) AS utf8_start,
                      CAST(utf8_count AS INTEGER) AS utf8_count, embedding_epoch = ? AS same_epoch,
                      typeof(ordinal) = 'integer' AND typeof(utf8_start) = 'integer' AND typeof(utf8_count) = 'integer'
                        AND usable_vector(embedding, (SELECT dimensions FROM memory_embedding_state WHERE id = 1)) AS usable
                    FROM memory_passages
                    WHERE memory_id = ? ORDER BY ordinal
                    """, arguments: [epoch, row.id])
                let matches = existing.count == ranges.count && ranges.indices.allSatisfy { index in
                    let slice = existing[index], range = ranges[index]
                    let usable: Bool = slice["usable"], ordinal: Int = slice["ordinal"], sameEpoch: Bool = slice["same_epoch"]
                    let start: Int = slice["utf8_start"], count: Int = slice["utf8_count"]
                    return usable && ordinal == index && sameEpoch
                        && start == row.content.utf8.distance(from: row.content.startIndex, to: range.lowerBound)
                        && count == row.content[range].utf8.count
                }
                if !matches {
                    if !existing.isEmpty {
                        try db.execute(sql: "DELETE FROM memory_passages WHERE memory_id = ?", arguments: [row.id])
                        removed.append(row.id)
                    }
                    if !ranges.isEmpty { owed.append(item) }
                }
            }
            return (owed, removed)
        }
        if !removed.isEmpty {
            invalidateRecallCache()
            await Self.publishMemoryChanges(removed, at: path)
        }
        return owed
    }

    func memoriesOwingPassages(epoch: MemoryEmbeddingEpoch, limit: Int, afterRowID: Int64?) async throws -> [PassageHolder] {
        try await dbPool.read { db in
            guard try Self.embeddingEpochState(in: db).activeEpoch == epoch.rawValue else { throw CancellationError() }
            return try Row.fetchAll(db, sql: """
                SELECT rowid AS row_id, id, content FROM memories
                WHERE \(Self.passageHolderSQL) AND (? IS NULL OR rowid > ?)
                  AND (passage_rule IS NOT ? OR passage_count IS NULL OR (passage_count <> 0 AND (
                    passage_count <> (SELECT count(*) FROM memory_passages p WHERE p.memory_id = memories.id)
                    OR EXISTS (SELECT 1 FROM memory_passages p WHERE p.memory_id = memories.id
                      AND (p.embedding_epoch <> memories.embedding_epoch OR p.ordinal < 0 OR p.ordinal >= memories.passage_count)))))
                ORDER BY rowid LIMIT ?
                """, arguments: [epoch.rawValue, Date().timeIntervalSince1970, afterRowID, afterRowID,
                                 MemoryPassageSplit.rule, max(1, limit)]).map { row in
                    try PassageHolder(rowID: row.decode(forColumn: "row_id"), id: row.decode(forColumn: "id"),
                                      content: row.decode(forColumn: "content"))
                }
        }
    }

    static func oweDamagedPassages(in db: Database) throws {
        try db.execute(sql: """
            DELETE FROM memory_passages WHERE memory_id IN (
                SELECT p.memory_id FROM memory_passages p JOIN memories m ON p.memory_id = m.id
                WHERE p.embedding_epoch IS NOT m.embedding_epoch OR typeof(p.ordinal) <> 'integer'
                   OR typeof(p.utf8_start) <> 'integer' OR typeof(p.utf8_count) <> 'integer'
                   OR p.utf8_start < 0 OR p.utf8_count <= 0
                   OR p.utf8_start > length(CAST(m.content AS BLOB)) - p.utf8_count
                   OR NOT usable_vector(p.embedding, (SELECT dimensions FROM memory_embedding_state WHERE id = 1)))
            """)
        VectorMath.sayDamaged(db.changesCount, in: "memory passages")
    }

    @discardableResult
    func landPassages(id: String, content: String, ranges: [Range<String.Index>], vectors: [[Float]],
                      epoch: MemoryEmbeddingEpoch) async throws -> Bool {
        guard !ranges.isEmpty, ranges.count == vectors.count else {
            throw MemoryStorageError.databaseUnavailable("The memory search model returned \(vectors.count) vectors for \(ranges.count) passages of \(id).")
        }
        let landed = try await dbPool.write { db -> Bool in
            guard try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM memories WHERE id = ? AND content = ? AND \(Self.passageHolderSQL)
                  AND passage_count = ? AND passage_rule = ?)
                """, arguments: [id, content, epoch.rawValue, Date().timeIntervalSince1970, ranges.count, MemoryPassageSplit.rule]) == true
            else { return false }
            try db.execute(sql: "DELETE FROM memory_passages WHERE memory_id = ?", arguments: [id])
            for (ordinal, (range, vector)) in zip(ranges, vectors).enumerated() {
                try Self.requireWritableEpoch(in: db, vector: vector, epoch: epoch.rawValue)
                try db.execute(sql: """
                    INSERT INTO memory_passages (memory_id, ordinal, utf8_start, utf8_count, embedding, embedding_epoch) VALUES (?, ?, ?, ?, ?, ?)
                    """, arguments: [id, ordinal, content.utf8.distance(from: content.startIndex, to: range.lowerBound),
                                     content[range].utf8.count, Self.encodeEmbedding(vector), epoch.rawValue])
            }
            return true
        }
        if landed {
            invalidateRecallCache()
            await Self.publishMemoryChanges([id], at: path)
        }
        return landed
    }

    static func passages(ids: [String]? = nil, in db: Database) throws -> [String: [MemoryPassage]] {
        var filter = "", arguments: StatementArguments = []
        if let ids {
            filter = " AND p.memory_id IN (SELECT value FROM json_each(?))"
            arguments = [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)]
        }
        var found: [String: [MemoryPassage]] = [:]
        let rows = try Row.fetchCursor(db, sql: """
            SELECT p.memory_id, p.utf8_start, p.utf8_count, p.embedding, p.embedding_epoch, m.content
            FROM memory_passages p JOIN memories m ON m.id = p.memory_id AND m.embedding_epoch = p.embedding_epoch
            WHERE m.status = 'active'\(filter) ORDER BY p.memory_id, p.ordinal
            """, arguments: arguments)
        var damaged = 0
        var parent: (id: String, content: String, bytes: [UInt8])?
        while let row = try rows.next() {
            let memory: String = try row.decode(forColumn: "memory_id"), epoch: String = try row.decode(forColumn: "embedding_epoch")
            if parent?.id != memory {
                let content: String = try row.decode(forColumn: "content")
                parent = (memory, content, Array(content.utf8))
            }
            guard let parent else { continue }
            let start: Int = try row.decode(forColumn: "utf8_start"), count: Int = try row.decode(forColumn: "utf8_count")
            guard start >= 0, count > 0, start <= parent.bytes.count - count,
                  let vector = try VectorMath.saved(row.decode(forColumn: "embedding")) else { damaged += 1; continue }
            let text = String(decoding: parent.bytes[start..<(start + count)], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            found[memory, default: []].append(MemoryPassage(content: parent.content, text: text, epoch: epoch, vector: vector))
        }
        VectorMath.sayDamaged(damaged, in: "memory passages")
        return found
    }
}
