import Darwin
import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryStorage+Dreams.swift` | Dreams held in mind: each dream a row, published with the night's boundary and how far it read the memories in one transaction, rested in place, and the earlier diary's one Arrival |

extension MemoryStorage {
    public struct Dream: Sendable, Equatable {
        public let name: String
        public let day: String
        public let text: String
        public let changedAt: String
        public let rested: Bool
    }

    public typealias DreamBoundary = (lastDreamedAt: Date, materialThrough: Date?, memoriesThrough: Int64?, exchangesSince: Double?)

    static let boundDreamMemoriesSQL = """
        UPDATE dream_boundary SET memories_through = COALESCE((
            SELECT MAX(d.seq) FROM dream_memories d JOIN memories m ON m.id = d.memory_id
            WHERE julianday(m.updated_at) <= julianday(COALESCE(material_through, last_dreamed_at))), 0)
        WHERE memories_through IS NULL
        """

    package func heldGoals(at now: Date) async throws -> [StoredMemory] {
        try await dbPool.read { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT \(Self.memoryProjectionColumns), last_used_at FROM memories
                WHERE status = 'active' AND lifecycle NOT IN \(MemoryLifecycle.recallExcludedSQL)
                ORDER BY created_at DESC
                """)
            var goals: [StoredMemory] = []
            while let row = try rows.next() {
                var memory = try Self.decodeMemoryProjection(row)
                memory.lastUsedAt = try row.decode(forColumn: "last_used_at")
                if MemoryKindStamp.kind(of: memory.metadata) == "goal", memory.isHeld(at: now) { goals.append(memory) }
            }
            return goals
        }
    }

    package func dreamMemories(after seq: Int64) async throws -> [(seq: Int64, memory: MemoryRecord)] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: """
                SELECT d.seq AS dream_seq, \(Self.memoryProjectionColumns)
                FROM dream_memories d JOIN memories m ON m.id = d.memory_id WHERE d.seq > ? ORDER BY d.seq
                """, arguments: [seq]).map { row -> (seq: Int64, memory: MemoryRecord) in
                    (try row.decode(forColumn: "dream_seq"), MemoryRecord(stored: try Self.decodeMemoryProjection(row)))
                }
        }
    }

    package func latestDreamPublication() async throws -> Date? {
        try await dbPool.read { db in
            guard let stamp = try String.fetchOne(db, sql: "SELECT MAX(changed_at) FROM dreams") else { return nil }
            guard let date = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(stamp) else {
                throw PersistenceCoreError.ioFailure("The latest dream publication time is unreadable.")
            }
            return date
        }
    }

    public func dreamBoundary() async throws -> DreamBoundary? {
        try await dbPool.read { db in try Self.dreamBoundary(in: db) }
    }

    package func dreamExchanges() async throws -> [String: String] {
        try await dbPool.read { db in
            try Row.fetchAll(db, sql: "SELECT source, revision FROM dream_exchanges").reduce(into: [:]) {
                $0[$1["source"] as String] = $1["revision"] as String
            }
        }
    }

    @discardableResult
    public func publishDream(
        name: String, day: String, text: String, previous: String?, identity: String,
        consumedThrough: Date, materialThrough: Date?, memoriesThrough: Int64?,
        exchangesSince: Double? = nil, exchanges: [String: String]? = nil
    ) async throws -> Bool {
        let written = try await dbPool.write { db -> Bool in
            let published = try String.fetchAll(db, sql: "SELECT text FROM dreams WHERE day = ?", arguments: [day])
                .contains { $0.components(separatedBy: "\n").contains(identity) }
            if !published {
                let held = try String.fetchOne(db, sql: "SELECT text FROM dreams WHERE name = ?", arguments: [name])
                guard held.map({ Array($0.utf8) }) == previous.map({ Array($0.utf8) }) else {
                    throw PersistenceCoreError.ioFailure(
                        "the dream for \(name) changed before its captured publication landed; preserved for repair")
                }
                try db.execute(
                    sql: """
                        INSERT INTO dreams (name, day, text, changed_at, rested) VALUES (?, ?, ?, ?, 0)
                        ON CONFLICT(name) DO UPDATE SET text = excluded.text, changed_at = excluded.changed_at, rested = 0
                        """,
                    arguments: [name, day, text, NativeTimestampFormat.fractionalZulu(Date())])
            }
            if !published, let exchanges {
                let record = try db.cachedStatement(sql: """
                    INSERT INTO dream_exchanges(source, revision) VALUES (?, ?)
                    ON CONFLICT(source) DO UPDATE SET revision = excluded.revision
                    """)
                for (source, revision) in exchanges { try record.execute(arguments: [source, revision]) }
            }
            let saved = try Self.dreamBoundary(in: db)
            let mark = saved.map { max($0.lastDreamedAt, consumedThrough) } ?? consumedThrough
            let material = [saved?.materialThrough, materialThrough].compactMap { $0 }.max()
            let memories = [saved?.memoriesThrough, memoriesThrough].compactMap { $0 }.max()
            try db.execute(
                sql: """
                    INSERT INTO dream_boundary (id, last_dreamed_at, material_through, memories_through, exchanges_since) VALUES (1, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        last_dreamed_at = excluded.last_dreamed_at, material_through = excluded.material_through,
                        memories_through = excluded.memories_through, exchanges_since = excluded.exchanges_since
                    """,
                arguments: [NativeTimestampFormat.fractionalZulu(mark), material.map(NativeTimestampFormat.fractionalZulu), memories,
                            saved?.exchangesSince ?? exchangesSince])
            return !published
        }
        if written { await Self.publishDreams(name, reason: "dream_published") }
        return written
    }

    public func dreams(day: String? = nil, rested: Bool? = nil, limit: Int? = nil) async throws -> [Dream] {
        try await dbPool.read { db in try Self.dreams(in: db, day: day, rested: rested, limit: limit) }
    }

    package func newestNightlyDream() async throws -> Dream? {
        try await dbPool.read { db in try Self.dreams(in: db, rested: false, nightly: true, limit: 1).first }
    }

    package func dreamListing(limit: Int) async throws -> (dreams: [Dream], total: Int) {
        try await dbPool.read { db in
            let dreams = try Self.dreams(in: db, limit: limit)
            let total = dreams.count < limit ? dreams.count : try Self.dreamCount(in: db)
            return (dreams, total)
        }
    }

    private static func dreams(
        in db: Database, day: String? = nil, rested: Bool? = nil, nightly: Bool = false, limit: Int?
    ) throws -> [Dream] {
        var clauses: [String] = []
        var arguments = StatementArguments()
        if let day {
            clauses.append("day = ?")
            arguments += [day]
        }
        if let rested {
            clauses.append("rested = ?")
            arguments += [rested]
        }
        if nightly { clauses.append("name = day") }
        var sql = "SELECT name, day, text, changed_at, rested FROM dreams"
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        sql += " ORDER BY day DESC, rested, name"
        if let limit { sql += " LIMIT \(max(0, limit))" }
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map(Self.heldDream)
    }

    public func dream(named name: String) async throws -> Dream? {
        try await dbPool.read { db in
            try Row.fetchOne(
                db, sql: "SELECT name, day, text, changed_at, rested FROM dreams WHERE name = ?", arguments: [name]
            ).map(Self.heldDream)
        }
    }

    public func dreamCount() async throws -> Int {
        try await dbPool.read { db in try Self.dreamCount(in: db) }
    }

    private static func dreamCount(in db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM dreams") ?? 0
    }

    @discardableResult
    public func restDreams(before day: String, where restful: @escaping @Sendable (String) -> Bool) async throws -> Int {
        let rested = try await dbPool.write { db -> [String] in
            let names = try Row.fetchAll(db, sql: "SELECT name, text FROM dreams WHERE rested = 0 AND day < ?", arguments: [day])
                .filter { restful($0["text"]) }.map { $0["name"] as String }
            for name in names {
                try db.execute(sql: "UPDATE dreams SET rested = 1 WHERE name = ?", arguments: [name])
            }
            return names
        }
        for name in rested { await Self.publishDreams(name, reason: "dream_rested") }
        return rested.count
    }

    public static func removeDreams(fromCopyAt database: URL) throws {
        let queue = try openCopy(at: database)
        try queue.write { db in
            guard try db.tableExists("dreams") else { return }
            try db.execute(sql: "DELETE FROM dreams; DELETE FROM dream_boundary; DELETE FROM dream_exchanges")
        }
        try queue.writeWithoutTransaction { db in try db.execute(sql: "VACUUM") }
        try queue.close()
    }

    static func arriveDreams(in db: Database, dataRoot: URL) throws {
        guard try Int.fetchOne(db, sql: "SELECT value FROM memory_metadata WHERE key = 'dreams_arrived'") == nil else { return }
        let diary = dataRoot.appendingPathComponent("dream_diary", isDirectory: true)
        func arrive(_ file: URL, modified: Date, rested: Bool) throws {
            let stem = file.deletingPathExtension().lastPathComponent
            let text = try arrivedText(Data(contentsOf: file))
            let named = dreamDay(stem)
            let day = named ?? NativeTimestampFormat.calendarDay(modified, timeZone: .gmt)
            if try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM dreams WHERE day = ? AND text = ?)", arguments: [day, text]) == true {
                return
            }
            var name = named == nil ? day + "_" + stem : stem
            if try name != name.trimmingCharacters(in: .whitespaces) || name.hasSuffix(".md")
                || String.fetchOne(db, sql: "SELECT name FROM dreams WHERE name = ?", arguments: [name]) != nil {
                name = day + "_" + UUID().uuidString
            }
            try db.execute(
                sql: "INSERT INTO dreams (name, day, text, changed_at, rested) VALUES (?, ?, ?, ?, ?)",
                arguments: [name, day, text, NativeTimestampFormat.fractionalZulu(modified), rested])
        }
        var earlier: [(file: URL, modified: Date, rested: Bool, rank: Int)] = []
        func gather(_ directory: URL, rested: Bool) throws {
            for entry in try arrivalListing(directory) {
                guard let found = try arrivalEntry(entry) else { continue }
                if found.kind == S_IFDIR, rested {
                    try gather(entry, rested: true)
                } else if found.kind == S_IFREG, entry.pathExtension.lowercased() == "md" {
                    let stem = entry.deletingPathExtension().lastPathComponent
                    earlier.append((entry, found.modified, rested, dreamDay(stem) == nil ? 2 : stem.count == 10 ? 0 : 1))
                }
            }
        }
        try gather(diary, rested: false)
        try gather(diary.appendingPathComponent("archive", isDirectory: true), rested: true)
        for dream in earlier.sorted(by: { ($0.rank, $0.file.path) < ($1.rank, $1.file.path) }) {
            try arrive(dream.file, modified: dream.modified, rested: dream.rested)
        }
        let state = diary.appendingPathComponent(".dream_state.json")
        var fields: [String: Any]?
        if try arrivalEntry(state)?.kind == S_IFREG {
            let bytes = try Data(contentsOf: state)
            fields = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
        }
        let stated = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(fields?["lastDreamedAt"] as? String)
        let material = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(fields?["materialThrough"] as? String)
        let last = try stated.map(NativeTimestampFormat.fractionalZulu) ?? String.fetchOne(db, sql: "SELECT MAX(changed_at) FROM dreams")
        if let last {
            try db.execute(
                sql: "INSERT OR IGNORE INTO dream_boundary (id, last_dreamed_at, material_through) VALUES (1, ?, ?)",
                arguments: [last, material.map(NativeTimestampFormat.fractionalZulu)])
            try db.execute(sql: boundDreamMemoriesSQL)
        }
        try db.execute(sql: "INSERT INTO memory_metadata (key, value) VALUES ('dreams_arrived', 1)")
    }

    private static func dreamDay(_ stem: String) -> String? {
        let day = String(stem.prefix(10))
        guard day.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        return stem == day || stem.dropFirst(10).first == "_" ? day : nil
    }

    private static func dreamBoundary(in db: Database) throws -> DreamBoundary? {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT last_dreamed_at, material_through, memories_through, exchanges_since FROM dream_boundary WHERE id = 1") else {
            return nil
        }
        let material: String? = row["material_through"]
        let materialThrough = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(material)
        guard let last = NativeTimestampFormat.parseTrimmedISO8601FractionalFirst(row["last_dreamed_at"] as String),
              material == nil || materialThrough != nil else {
            throw MemoryV2Error.underlying("The dream boundary holds a time that cannot be read.")
        }
        return (last, materialThrough, row["memories_through"], row["exchanges_since"])
    }

    private static func heldDream(_ row: Row) -> Dream {
        Dream(name: row["name"], day: row["day"], text: row["text"], changedAt: row["changed_at"], rested: row["rested"])
    }

    private static func publishDreams(_ name: String, reason: String) async {
        await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
            namespace: "dreams",
            stableID: name,
            operation: .changed,
            reason: reason
        ))
    }
}
