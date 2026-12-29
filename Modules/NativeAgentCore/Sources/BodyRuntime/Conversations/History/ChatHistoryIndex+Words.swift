import Foundation
import GRDB
import NativeAgentCore
// Blueprint: | `ChatHistoryIndex+Words.swift` | The words of what was said, filed in the history index as they were counted: under each word, by blocks of 256 lines, every passage that holds it and how often. A question reads only the words it asks for, how often a word was ever said is read from the same rows, and a line no transcript holds any more takes its words with it |

struct HistoryPosting {
    let line: Int
    let passage: Int
    let count: Int

    static func block(of line: Int) -> Int { line >> 8 }

    init(line: Int, passage: Int, count: Int) {
        (self.line, self.passage, self.count) = (line, passage, count)
    }

    private init(_ bits: UInt64) {
        self.init(line: Int(bits >> 32), passage: Int(bits >> 12 & 0xF_FFFF), count: Int(bits & 0xFFF))
    }

    private var bits: UInt64 { UInt64(line) << 32 | UInt64(passage & 0xF_FFFF) << 12 | UInt64(min(count, 0xFFF)) }

    static func packed(_ postings: [HistoryPosting]) -> Data {
        postings.reduce(into: Data(capacity: postings.count * 8)) { data, posting in
            for shift in stride(from: 0, to: 64, by: 8) { data.append(UInt8(truncatingIfNeeded: posting.bits >> UInt64(shift))) }
        }
    }

    static func unpacked(_ data: Data) -> [HistoryPosting] {
        unsafe data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            stride(from: 0, to: raw.count - 7, by: 8).map {
                HistoryPosting(UInt64(littleEndian: unsafe raw.loadUnaligned(fromByteOffset: $0, as: UInt64.self)))
            }
        }
    }
}

extension ChatHistoryIndex {
    static func packed(_ lengths: [Int32]) -> Data {
        Data(lengths.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] })
    }

    static func lengths(_ packed: Data) -> [Int32] {
        stride(from: packed.startIndex, to: packed.endIndex - 1, by: 2).map { Int32(packed[$0]) | Int32(packed[$0 + 1]) << 8 }
    }

    static func file(_ said: [(line: Int, words: HistoryPassages.Words)], in db: Database) throws {
        var filed: [String: [HistoryPosting]] = [:]
        for (line, words) in said {
            for (word, counts) in words.terms {
                filed[word, default: []] += counts.map { HistoryPosting(line: line, passage: Int($0.passage), count: Int($0.count)) }
            }
        }
        let known = try db.cachedStatement(sql: "SELECT number FROM word WHERE word = ?")
        let learn = try db.cachedStatement(sql: "INSERT INTO word (word) VALUES (?)")
        let join = try db.cachedStatement(sql: """
            INSERT INTO posting (word, block, entries) VALUES (?, ?, ?)
            ON CONFLICT(word, block) DO UPDATE SET entries = CAST(entries || excluded.entries AS BLOB)
            """)
        for (word, postings) in filed {
            var number = try Int.fetchOne(known, arguments: [word])
            if number == nil {
                try learn.execute(arguments: [word])
                number = Int(db.lastInsertedRowID)
            }
            for (block, postings) in Dictionary(grouping: postings, by: { HistoryPosting.block(of: $0.line) }) {
                try join.execute(arguments: [number, block, HistoryPosting.packed(postings)])
            }
        }
    }

    static func unfile(_ gone: [(line: Int, words: HistoryPassages.Words)], in db: Database) throws {
        var filed: [String: Set<Int>] = [:]
        for (line, words) in gone {
            for word in words.terms.keys { filed[word, default: []].insert(line) }
        }
        let known = try db.cachedStatement(sql: "SELECT number FROM word WHERE word = ?")
        let held = try db.cachedStatement(sql: "SELECT entries FROM posting WHERE word = ? AND block = ?")
        let keep = try db.cachedStatement(sql: "UPDATE posting SET entries = ? WHERE word = ? AND block = ?")
        let drop = try db.cachedStatement(sql: "DELETE FROM posting WHERE word = ? AND block = ?")
        let forget = try db.cachedStatement(sql: "DELETE FROM word WHERE number = ? AND NOT EXISTS (SELECT 1 FROM posting WHERE word = ?)")
        for (word, lines) in filed {
            guard let number = try Int.fetchOne(known, arguments: [word]) else { continue }
            for block in Set(lines.map(HistoryPosting.block)) {
                guard let entries = try Data.fetchOne(held, arguments: [number, block]) else { continue }
                let left = HistoryPosting.unpacked(entries).filter { !lines.contains($0.line) }
                if left.isEmpty { try drop.execute(arguments: [number, block]) }
                else { try keep.execute(arguments: [HistoryPosting.packed(left), number, block]) }
            }
            try forget.execute(arguments: [number, number])
        }
    }

    static let tellingWeight = 0.3

    struct Telling: Sendable {
        var saysLittle = true
        var rarity: [String: Double] = [:]
    }

    @concurrent static func telling(_ words: String, dataRoot: URL) async -> Telling {
        do {
            let picture = try shared(dataRoot: dataRoot).picture()
            let joining = RecallLexicalNormalization.joiningWords(words).flatMap(HistoryPassages.terms)
            let rarity = try picture.rarity(of: Array(Set(HistoryPassages.terms(words)))).merging(joining.map { ($0, 0) }) { _, none in none }
            return Telling(saysLittle: rarity.values.reduce(0, +) < tellingWeight, rarity: rarity)
        } catch {
            nativeLog("How much an ask says could not be weighed: %@", error.localizedDescription)
            return Telling()
        }
    }

    static func hits(of words: [String], in db: Database) throws -> [String: Int] {
        let count = try db.cachedStatement(sql: """
            SELECT coalesce(sum(length(p.entries)), 0) / 8 FROM word w JOIN posting p ON p.word = w.number WHERE w.word = ?
            """)
        return try words.reduce(into: [:]) { $0[$1] = try Int.fetchOne(count, arguments: [$1]) ?? 0 }
    }

    static func postings(for terms: [String], parts: Bool, in db: Database) throws -> [String: [HistoryPosting]] {
        let whole = try db.cachedStatement(sql: "SELECT number, word FROM word WHERE word = ?")
        let part = try db.cachedStatement(sql: "SELECT number, word FROM word WHERE instr(word, ?) > 0")
        let read = try db.cachedStatement(sql: "SELECT entries FROM posting WHERE word = ? ORDER BY block")
        var words: [Int: String] = [:]
        for term in terms {
            try Task.checkCancellation()
            for word in try Row.fetchAll(parts && !HistoryPassages.isWholeOnly(term) ? part : whole, arguments: [term]) { words[word["number"]] = word["word"] }
        }
        var found: [String: [HistoryPosting]] = [:]
        for (number, word) in words {
            try Task.checkCancellation()
            for entries in try Data.fetchAll(read, arguments: [number]) { found[word, default: []] += HistoryPosting.unpacked(entries) }
        }
        return found
    }
}
