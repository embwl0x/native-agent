import Foundation
import GRDB
import MindCore
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `HistoryPicture.swift` | `HistoryPicture`: what every saved conversation held at one moment. Its lines, their places in the transcripts asked for and their words are one commit, so a search, a lead and one message's lookup read on while new messages are saved, and none of them sees half of a change. Rows and receipts are opened only for the lines a reader names |

struct HistoryPicture: Sendable {
    struct Look {
        var holdsMessage = false
        var malformed = 0
        var misshapen = 0
    }

    let said: SaidLines
    let read: [URL: ChatHistoryIndex.Manifest]
    let failed: [URL: any Error]
    fileprivate let saved: DatabaseSnapshot
    fileprivate let index: ChatHistoryIndex
    fileprivate let pool: DatabasePool

    func reading<Value>(_ value: (Database) throws -> Value) throws -> Value { try index.using(pool) { _ in try saved.read(value) } }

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

extension ChatHistoryIndex {
    func picture(_ read: [URL: Manifest] = [:], failed: [URL: any Error] = [:], in standing: DatabasePool? = nil) throws -> HistoryPicture {
        try using(standing) { pool in
            try said.withLock { said in
                let saved = try pool.makeSnapshot()
                let lines = try said ?? SaidLines(saved.read { try SaidLines.lines(in: $0) })
                said = lines
                return HistoryPicture(said: lines, read: read, failed: failed, saved: saved, index: self, pool: pool)
            }
        }
    }
}
