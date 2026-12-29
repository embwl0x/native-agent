import Foundation
import GRDB
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `HistoryPicture.swift` | `HistorySnapshot` holds transcript positions and words at one commit for search and lookup. `HistoryPicture` adds the same commit's line metadata for ranking |

struct HistorySnapshot: Sendable {
    struct Look {
        var holdsMessage = false
        var malformed = 0
        var misshapen = 0
    }

    let read: [URL: ChatHistoryIndex.Manifest]
    let failed: [URL: any Error]
    fileprivate let saved: DatabaseSnapshot
    fileprivate let index: ChatHistoryIndex
    fileprivate let pool: DatabasePool

    func reading<Value>(_ value: (Database) throws -> Value) throws -> Value { try index.using(pool) { _ in try saved.read(value) } }

    func looks(for message: String) throws -> [URL: Look] {
        guard !read.isEmpty else { return [:] }
        let files = read.values.map { String($0.file) }.joined(separator: ",")
        let found = try reading { db in
            try Row.fetchAll(db, sql: """
                SELECT DISTINCT h.file, l.number, l.shape, l.identity = '' AS blank, coalesce(l.message_id = ? AND l.valid = 1, 0) AS asked
                FROM held h JOIN line l ON l.number = h.line
                WHERE h.file IN (\(files)) AND (l.shape != 2 OR (l.message_id = ? AND l.valid = 1))
                """, arguments: [message, message]).reduce(into: [Int: Look]()) { looks, line in
                    let file: Int = line["file"], shape: Int = line["shape"], isBlank: Bool? = line["blank"]
                    if line["asked"] as Bool { looks[file, default: Look()].holdsMessage = true }
                    if shape == 0, isBlank == false { looks[file, default: Look()].malformed += 1 }
                    if shape == 1 { looks[file, default: Look()].misshapen += 1 }
                }
        }
        return read.mapValues { found[$0.file] ?? Look() }
    }
}

struct HistoryPicture: Sendable {
    let said: SaidLines
    let snapshot: HistorySnapshot
    var read: [URL: ChatHistoryIndex.Manifest] { snapshot.read }

    func reading<Value>(_ value: (Database) throws -> Value) throws -> Value { try snapshot.reading(value) }

    func passages(for terms: [String], parts: Bool) throws -> HistoryPassages {
        HistoryPassages(said, try reading { try ChatHistoryIndex.postings(for: terms, parts: parts, in: $0) })
    }

    func rarity(of words: [String]) throws -> [String: Double] {
        let passages = said.passages, most = MemoryRecallScoring.rarity(hits: 0, among: passages)
        return try reading { try ChatHistoryIndex.hits(of: words, in: $0) }.mapValues { MemoryRecallScoring.rarity(hits: $0, among: passages) / most }
    }

    func weights(of texts: [String]) throws -> [Double] {
        let words = texts.map { Set(HistoryPassages.terms($0)) }
        let rarity = try self.rarity(of: Array(words.reduce(into: Set<String>()) { $0.formUnion($1) }))
        return words.map { $0.reduce(0) { $0 + (rarity[$1] ?? 0) } }
    }

    func artifactLines(in manifest: ChatHistoryIndex.Manifest) throws -> [Int: String] {
        try reading { db in
            try Row.fetchAll(db, sql: """
                SELECT h.line, coalesce(r.peer, l.peer, '') AS source FROM held h JOIN line l ON h.line = l.number
                LEFT JOIN receipt r ON r.line = l.number
                WHERE h.file = ? AND l.valid = 1 AND l.shape = 2 AND l.refs IS NOT NULL
                """, arguments: [manifest.file]).reduce(into: [:]) { $0[$1["line"] as Int] = $1["source"] as String }
        }
    }

    func rows(_ lines: [Int], receipts: Bool) throws -> [Int: ChatHistorySearchRow] {
        try reading { db in
            let line = try db.cachedStatement(sql: receipts ? """
                SELECT l.*, r.content AS receipt_content, r.searchable AS receipt_searchable, r.instant AS receipt_instant, r.peer AS receipt_peer
                FROM line l LEFT JOIN receipt r ON r.line = l.number WHERE l.number = ?
                """ : """
                SELECT l.*, r.instant AS receipt_instant, r.peer AS receipt_peer
                FROM line l LEFT JOIN receipt r ON r.line = l.number WHERE l.number = ?
                """)
            let decoder = JSONDecoder()
            var rows: [Int: ChatHistorySearchRow] = [:]
            for number in Set(lines) {
                try Task.checkCancellation()
                guard let found = try Row.fetchOne(line, arguments: [number]) else { throw CocoaError(.fileReadCorruptFile) }
                rows[number] = try autoreleasepool { try ChatHistorySearchRow(found, receipts: receipts, decoder: decoder) }
            }
            return rows
        }
    }

    func receipts(in files: [(file: URL, isWhole: Bool)], after: Date?, before: Date?) throws -> SaidLines {
        var found = SaidLines()
        try reading { db in
            for (file, isWhole) in files {
                try Task.checkCancellation()
                guard let held = read[file] else { continue }
                found.admit(try SaidLines.receipts(in: held.file, after: isWhole ? after : nil, before: isWhole ? before : nil, db: db))
            }
        }
        return found
    }

    func toolsByRun(in files: [(session: String, file: URL)]) throws -> [String: [String: Set<String>]] {
        try reading { db in
            let ran = try db.cachedStatement(sql: """
                SELECT DISTINCT l.run_id, l.tool FROM held h JOIN line l ON l.number = h.line
                WHERE h.file = ? AND lower(l.role) = 'tool' AND l.run_id != '' AND l.tool IS NOT NULL
                """)
            var tools: [String: [String: Set<String>]] = [:]
            for (session, file) in files {
                try Task.checkCancellation()
                guard let held = read[file] else { continue }
                for row in try Row.fetchAll(ran, arguments: [held.file]) {
                    tools[session, default: [:]][row["run_id"] as String, default: []].insert(row["tool"] as String)
                }
            }
            return tools
        }
    }
}

extension ChatHistoryIndex {
    func snapshot(of files: [URL]) throws -> HistorySnapshot {
        try capture(files) { snapshot, _ in snapshot }
    }

    func picture(of files: [URL]? = nil) throws -> HistoryPicture {
        try capture(files) { snapshot, said in
            let lines = try said ?? snapshot.saved.read { try SaidLines(in: $0) }
            said = lines
            return HistoryPicture(said: lines, snapshot: snapshot)
        }
    }

    private func capture<Value: Sendable>(_ files: [URL]?, _ make: (HistorySnapshot, inout SaidLines?) throws -> Value) throws -> Value {
        func take(_ read: [URL: Manifest], _ failed: [URL: any Error], in standing: DatabasePool?) throws -> Value {
            try using(standing) { pool in
                try said.withLock { lines in
                    try make(HistorySnapshot(read: read, failed: failed, saved: pool.makeSnapshot(), index: self, pool: pool), &lines)
                }
            }
        }
        guard let files else { return try take([:], [:], in: nil) }
        return try absorption.withLock { held in
            let (read, failed) = try manifests(of: files, &held)
            return try take(read, failed, in: held.pool)
        }
    }
}
