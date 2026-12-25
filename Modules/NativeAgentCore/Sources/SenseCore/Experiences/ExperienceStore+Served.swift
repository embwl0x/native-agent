import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `ExperienceStore+Served.swift` | Where each memory has served: the newest eight asks a reply stood on it and the newest eight it was passed over for, each kept as the ask's turn with a comparable reading and strength when known, whose vector and audience stay in its meeting; a use takes back what was passed over for the same ask, an ask without a vector teaches nothing, the asks an opening is compared with are held ready, and what the user's own asks made of some memories is counted |

extension ExperienceStore {
    static let servedSchema = """
        CREATE TABLE IF NOT EXISTS served (memory TEXT NOT NULL, heard TEXT NOT NULL, at TEXT NOT NULL, used INTEGER NOT NULL,
                                           PRIMARY KEY (memory, heard));
        CREATE INDEX IF NOT EXISTS served_heard ON served(heard);
        """
    static func prepareServed(in db: Database) throws {
        try db.execute(sql: servedSchema)
        if try !db.columns(in: "served").contains(where: { $0.name == "reading" }) {
            try db.execute(sql: "ALTER TABLE served ADD COLUMN reading TEXT; ALTER TABLE served ADD COLUMN strength REAL")
        }
    }

    private static let servedAsksKept = 8
    private static let servedCrowd = 512

    package func serve(_ used: [String], passed: [(memory: String, reading: String?, strength: Double?)] = [], for heard: String, sameAsk mark: Double) throws {
        let key = try write { db -> ServedAsks.Key? in
            guard let ask = try Row.fetchOne(db, sql: "SELECT at, audience, epoch, vector FROM meeting WHERE heard = ? AND vector IS NOT NULL",
                                             arguments: [heard]) else { return nil }
            let at: String = ask["at"], key = ServedAsks.Key(audience: ask["audience"], epoch: ask["epoch"])
            var query = VectorMath.CosineQuery(packed: ask["vector"])
            for (memory, stood, reading, strength) in used.map({ ($0, true, nil as String?, nil as Double?) })
                + passed.map({ ($0.memory, false, $0.reading, $0.strength) }) {
                let again = try Row.fetchAll(db, sql: """
                    SELECT s.heard, s.used, s.at, m.vector FROM served s JOIN meeting m ON m.heard = s.heard
                    WHERE s.memory = ? AND m.audience = ? AND m.epoch = ? AND m.vector IS NOT NULL
                    """, arguments: [memory, key.audience, key.epoch]).filter { query.score(packed: $0["vector"]) >= mark }
                    .map { (heard: $0["heard"] as String, used: $0["used"] as Bool, at: $0["at"] as String) }
                if !stood, again.contains(where: { $0.used && ($0.heard == heard || $0.at > at) }) { continue }
                for mark in again where mark.at <= at && (stood || !mark.used) {
                    try db.execute(sql: "DELETE FROM served WHERE memory = ? AND heard = ?", arguments: [memory, mark.heard])
                }
                try db.execute(sql: "INSERT OR REPLACE INTO served (memory, heard, at, used, reading, strength) VALUES (?, ?, ?, ?, ?, ?)",
                               arguments: [memory, heard, at, stood, reading, strength])
                try db.execute(sql: """
                    DELETE FROM served WHERE memory = :memory AND used = :used AND heard NOT IN (
                        SELECT heard FROM served WHERE memory = :memory AND used = :used ORDER BY at DESC, heard LIMIT \(Self.servedAsksKept))
                    """, arguments: ["memory": memory, "used": stood])
            }
            return key
        }
        if let key { try holdServed([key]) }
    }

    @concurrent package nonisolated func stood(_ memories: [String]) async throws -> [String: (used: Int, passed: Int)] {
        guard !memories.isEmpty else { return [:] }
        let ids = String(decoding: try JSONEncoder().encode(memories), as: UTF8.self)
        return try await recordedPool().read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT s.memory, sum(s.used) AS used, sum(1 - s.used) AS passed FROM served s JOIN meeting m ON m.heard = s.heard
                WHERE s.memory IN (SELECT value FROM json_each(?)) AND substr(m.audience || char(10), 1, 5) = 'user' || char(10) GROUP BY s.memory
                """, arguments: [ids])
            return Dictionary(rows.map { ($0["memory"] as String, (used: $0["used"] as Int, passed: $0["passed"] as Int)) }, uniquingKeysWith: { first, _ in first })
        }
    }

    package func refreshServed() throws { try holdServed(Array(servedAsks.withLock { $0.keys })) }

    @concurrent package nonisolated func served(_ key: ServedAsks.Key) async throws -> ServedAsks {
        if let held = servedAsks.withLock({ $0[key] }) { return held }
        try await opening()
        return try await readServed(key)
    }

    private func readServed(_ key: ServedAsks.Key) throws -> ServedAsks {
        if let held = servedAsks.withLock({ $0[key] }) { return held }
        try holdServed([key])
        return servedAsks.withLock { $0[key] } ?? ServedAsks([], marks: [])
    }

    private func holdServed(_ keys: [ServedAsks.Key]) throws {
        do {
            let fresh = try database().read { db in try keys.map { ($0, try Self.served($0, in: db)) } }
            servedAsks.withLock { held in for (key, asks) in fresh { held[key] = asks } }
        } catch {
            servedAsks.withLock { held in for key in keys { held[key] = nil } }
            throw error
        }
    }

    private static func served(_ key: ServedAsks.Key, in db: Database) throws -> ServedAsks {
        let whose = "audience = :audience AND epoch = :epoch AND vector IS NOT NULL"
        let arguments: StatementArguments = ["audience": key.audience, "epoch": key.epoch]
        let marks = try Row.fetchAll(db, sql: "SELECT s.memory, s.heard, s.at, s.used, s.reading, s.strength FROM served s JOIN meeting m ON m.heard = s.heard WHERE \(whose)",
                                     arguments: arguments).map { ServedAsks.Mark(memory: $0["memory"], heard: $0["heard"], at: $0["at"], used: $0["used"],
                                                                                 reading: $0["reading"], strength: $0["strength"]) }
        guard !marks.isEmpty else { return ServedAsks([], marks: []) }
        let asks = try Row.fetchAll(db, sql: """
            SELECT heard, vector FROM meeting WHERE \(whose) AND (heard IN (SELECT heard FROM served)
                OR heard IN (SELECT heard FROM meeting WHERE \(whose) ORDER BY at DESC LIMIT \(Self.servedCrowd)))
            """, arguments: arguments).map { (heard: $0["heard"] as String, vector: Meeting.unpacked($0["vector"] as Data)) }
        return ServedAsks(asks, marks: marks)
    }
}
