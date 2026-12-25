import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `SaidLines.swift` | `SaidLines`: every saved message as a search asks for it: who said it, when and in which run, and how long its passages are. It holds no words: those stay filed in the history index, and a question brings only the ones it asks for (`HistoryPicture`). A line is found by its number or its hash, and let go when no transcript holds it any more |

struct SaidLines: Sendable {
    struct Line: Sendable {
        let number: Int
        let hash: Data
        let isMessage: Bool
        let isBlank: Bool
        let hasWords: Bool
        let identity: String
        let role: String
        let runId: String?
        let messageId: String?
        let timestamp: String?
        let instant: Date?
        let author: String?
        let peer: String?
        let attribution: MessageAttribution?
        let lengths: [Int32]
        let cutsAWord: Bool

        fileprivate init(_ row: Row, decoder: JSONDecoder) throws {
            number = row["number"]
            hash = row["hash"]
            let valid: Bool = row["valid"], shape: Int = row["shape"], messageId: String? = row["message_id"]
            isMessage = valid && shape == 2
            identity = row["identity"] ?? messageId ?? ""
            isBlank = !valid && identity.isEmpty
            hasWords = row["has_words"]
            role = ((row["role"] as String?) ?? "unknown").lowercased()
            runId = row["run_id"]
            self.messageId = messageId
            timestamp = row["timestamp"]
            instant = (row["at"] as Double?).map(Date.init(timeIntervalSince1970:))
            author = row["author"]
            peer = row["peer"]
            attribution = try (row["attribution"] as Data?).map { try decoder.decode(MessageAttribution.self, from: $0) }
            lengths = (row["lengths"] as Data?).map(ChatHistoryIndex.lengths) ?? []
            cutsAWord = row["cut"]
        }
    }

    private(set) var lines: [Line] = []
    private(set) var passages = 0
    private var places: [Int: Int] = [:]
    private var hashes: [Data: Int] = [:]

    var isWorn: Bool { lines.count > 2 * places.count }

    var heldBytes: Int { lines.count * (MemoryLayout<Line>.stride + 256) }

    init(_ lines: [Line] = []) { admit(lines) }

    func place(of number: Int) -> Int? { places[number] }

    func place(of hash: Data) -> Int? { hashes[hash] }

    mutating func admit(_ fresh: [Line]) {
        for line in fresh where places[line.number] == nil {
            places[line.number] = lines.count
            hashes[line.hash] = lines.count
            lines.append(line)
            passages += line.lengths.count { $0 > 0 }
        }
    }

    mutating func letGo(_ numbers: [Int]) {
        for number in numbers {
            guard let place = places.removeValue(forKey: number) else { continue }
            hashes[lines[place].hash] = nil
            passages -= lines[place].lengths.count { $0 > 0 }
        }
    }

    private static let columns = """
        l.number, l.hash, l.valid, l.shape, l.has_words, l.identity, l.message_id, l.role, l.run_id, l.timestamp, l.author, l.attribution,
        l.lengths, l.cut
        """

    static func linked(_ numbers: Set<Int>, in db: Database) throws -> [Line] {
        let statement = try db.cachedStatement(sql: "SELECT \(columns), r.instant AS at, r.peer FROM line l JOIN receipt r ON r.line = l.number WHERE l.number = ?")
        let decoder = JSONDecoder()
        return try numbers.compactMap { number in
            try Task.checkCancellation()
            guard let row = try Row.fetchOne(statement, arguments: [number]) else { throw CocoaError(.fileReadCorruptFile) }
            return try Line(row, decoder: decoder)
        }
    }

    static func lines(after newest: Int = 0, in db: Database) throws -> [Line] {
        try read(db, "SELECT \(columns), l.instant AS at, l.peer FROM line l WHERE l.number > ? AND l.said = 1", [newest])
    }

    static func receipts(in file: Int, after: Date?, before: Date?, db: Database) throws -> [Line] {
        let since = after.map { $0.timeIntervalSince1970 - 1 }, until = before.map { $0.timeIntervalSince1970 + 1 }
        return try read(db, """
            SELECT \(columns), r.instant AS at, r.peer FROM held h JOIN line l ON l.number = h.line LEFT JOIN receipt r ON r.line = l.number
            WHERE h.file = ? AND (r.line IS NOT NULL OR l.valid = 0 OR l.shape != 2)
                AND (r.instant IS NULL OR ((? IS NULL OR r.instant >= ?) AND (? IS NULL OR r.instant <= ?)))
            """, [file, since, since, until, until])
    }

    private static func read(_ db: Database, _ sql: String, _ arguments: StatementArguments) throws -> [Line] {
        let decoder = JSONDecoder(), rows = try Row.fetchCursor(db.cachedStatement(sql: sql), arguments: arguments)
        var lines: [Line] = []
        while let row = try rows.next() { lines.append(try Line(row, decoder: decoder)) }
        return lines
    }
}
