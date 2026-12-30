import Foundation
import GRDB
import PersistenceCore
import SenseCore
// Blueprint: | `Asked.swift` | `Asked`: requests in either direction, one row for each door and key: who asked what (`digest`), how it stands, whether it is still open, and the answer. A claim is one insert that does nothing when the row stands; an answer goes by the row's own age, when the table is written to, and the row stays |

struct Asked: Sendable {
    enum Door: String, CaseIterable, Sendable {
        case message = "agent.message"
        case task = "agent.task"
        case claudeReply = "reply.claude"
        case contactReply = "reply.contact"
        case humanReply = "reply.human"
        case mirrorReply = "reply.mirror"
        case chat = "phone.chat"
        case act = "phone.act"
        case phoneRequest = "phone.request"

        var name: String {
            switch self {
            case .message, .task: "A message from another agent"
            case .claudeReply, .contactReply, .humanReply, .mirrorReply: "A reply of mine"
            case .chat: "A message between me and the phone"
            case .act: "Something asked for on the phone"
            case .phoneRequest: "Something I asked of the phone"
            }
        }
    }

    struct Kept: Sendable {
        let key: String
        var digest: String?
        var state: String
        var at: Date
        var open = false
        var ages = false
        var facts: String
        var answer: String?
        var revision: String?

        var answerIsGone: Bool { answer?.isEmpty == true }
    }

    struct Unreadable: LocalizedError, Sendable {
        let door: Door
        let key: String
        let place: String

        var errorDescription: String? {
            "\(door.name) has a saved record that does not read, so it was not done again. The record is kept at \(place)."
        }
    }

    static let relativePath = "asked/asked.sqlite"
    static let unreadable = "unreadable"
    private static let answersStay: TimeInterval = 30 * 86_400

    static func url(_ root: URL) -> URL { root.appendingPathComponent(relativePath) }
    static func at(_ root: URL) -> Asked { Asked(folder: url(root).deletingLastPathComponent(), kept: RowStore.at(url(root), shape(root))) }

    private let folder: URL
    private let kept: RowStore

    @concurrent func prepare() async throws { _ = try kept.read { _ in } }

    func holding<Value: Sendable>(_ door: Door, _ key: String, _ body: @Sendable () async throws -> Value) async throws -> Value {
        try await DurableFiles.withFileLock(line(door, key), body)
    }

    func line(_ door: Door, _ key: String) -> URL { folder.appendingPathComponent(door.rawValue + "-" + key) }

    func rows(_ door: Door, keys: [String]) throws -> [String: Kept] {
        guard !keys.isEmpty else { return [:] }
        let rows = try find([door], "key IN (SELECT value FROM json_each(?))", [try Self.text(keys)])
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.row.key, $0.row) })
    }

    func row(_ door: Door, _ key: String, in page: [String: Kept]? = nil) throws -> Kept? {
        let row = if let page { page[key] } else { try find([door], "key = ?", [key]).first?.row }
        guard let found = row else { return nil }
        guard found.state != Self.unreadable else { throw Unreadable(door: door, key: key, place: found.facts) }
        return found
    }

    func rows(_ doors: [Door], where matching: String = "1", _ arguments: StatementArguments = [],
              answers: Bool = true) throws -> [(door: Door, row: Kept)] {
        try find(doors, "state IS NOT '\(Self.unreadable)' AND (\(matching))", arguments, answers: answers)
    }

    func unread(_ doors: [Door] = Door.allCases) throws -> [Unreadable] {
        try find(doors, "open AND state = '\(Self.unreadable)'").map { Unreadable(door: $0.door, key: $0.row.key, place: $0.row.facts) }
    }

    func save(_ door: Door, _ row: Kept) throws {
        try kept.write { db in
            if ReplyCompletionLedger.delegationDoors.contains(door), ReplyReceipt.Standing(rawValue: row.state) != nil {
                try Self.prepareChanges(db)
                try db.execute(sql: "INSERT OR REPLACE INTO reply_changes(door, key, revision) VALUES (?, ?, ?)",
                               arguments: [door.rawValue, row.key, UUID().uuidString])
            }
            try Self.put(db, door, row)
            try Self.letAnswersGo(db)
        }
    }

    func claim(_ door: Door, _ row: Kept, with other: (door: Door, row: Kept)) throws -> Bool {
        try kept.write { db in
            try Self.insert(db, door, row, standing: "DO NOTHING")
            guard db.changesCount == 1 else { return false }
            try Self.put(db, other.door, other.row)
            try Self.letAnswersGo(db)
            return true
        }
    }

    private static func hasPickup(_ db: Database) throws -> Bool {
        try db.columns(in: "asked").contains { $0.name == "pickup" }
    }

    func holdAnswer(key: String, address: String) throws {
        try kept.write { db in
            if try !Self.hasPickup(db) {
                try db.execute(sql: """
                    ALTER TABLE asked ADD COLUMN pickup TEXT;
                    CREATE INDEX asked_pickup ON asked(at) WHERE pickup IS NOT NULL;
                    """)
            }
            try db.execute(sql: "UPDATE asked SET pickup = coalesce(pickup, ?) WHERE door = ? AND key = ? AND state != ?",
                           arguments: [address, Door.task.rawValue, key, Self.unreadable])
            guard db.changesCount == 1 else { throw AgentContactFailure.missing }
        }
    }

    func heldAnswers(owner: String, unclaimedIn run: String) throws -> [(key: String, address: String)] {
        try kept.read { db -> [(key: String, address: String)] in
            guard try Self.hasPickup(db) else { return [] }
            return try Row.fetchAll(db, sql: """
                SELECT key, pickup FROM asked WHERE pickup IS NOT NULL AND door = ? AND state = 'completed'
                    AND CASE WHEN json_valid(pickup) THEN json_extract(pickup, '$.owner') = ? AND instr(coalesce(json_extract(pickup, '$.claim'), ''), ?) = 0 END
                ORDER BY at, key
                """, arguments: [Door.task.rawValue, owner, run]).map { (key: $0["key"], address: $0["pickup"]) }
        } ?? []
    }

    @discardableResult
    func changePickup(key: String, from address: String? = nil, to next: String? = nil) throws -> Bool {
        if address == nil, try kept.read({ try Self.hasPickup($0) }) != true { return false }
        return try kept.write { db in
            try db.execute(sql: "UPDATE asked SET pickup = ? WHERE door = ? AND key = ? AND pickup IS NOT NULL AND (? IS NULL OR pickup = ?)",
                           arguments: [next, Door.task.rawValue, key, address, address])
            return db.changesCount == 1
        }
    }

    private static func prepareChanges(_ db: Database) throws {
        guard try !db.tableExists("reply_changes") else { return }
        try db.execute(sql: "CREATE TABLE reply_changes(door TEXT NOT NULL, key TEXT NOT NULL, revision TEXT NOT NULL, PRIMARY KEY(door, key))")
        try db.execute(sql: """
            INSERT INTO reply_changes SELECT door, key, 'prior' FROM asked
            WHERE door IN (SELECT value FROM json_each(?)) AND state IN (SELECT value FROM json_each(?))
            """, arguments: [try text(ReplyCompletionLedger.delegationDoors.map(\.rawValue)), try text(ReplyReceipt.Standing.allCases.map(\.rawValue))])
    }

    func replyChanges() throws -> [(door: Door, row: Kept)] {
        if try kept.read({ try $0.tableExists("reply_changes") }) != true {
            try kept.write(Self.prepareChanges)
        }
        return try find(ReplyCompletionLedger.delegationDoors, """
            (door, key) IN (
                SELECT door, key FROM reply_changes
                UNION SELECT door, key FROM asked WHERE door IN (SELECT value FROM json_each(?))
                    AND state IN ('owed', 'sent_unconfirmed', 'failed_before_answer', 'unreadable')
            )
            """, [try Self.text(ReplyCompletionLedger.delegationDoors.map(\.rawValue))], answers: false, changes: true)
    }

    func hasPriorReplies() throws -> Bool {
        try kept.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM reply_changes WHERE revision = 'prior')") == true
        } != false
    }

    func acknowledge(_ handled: [ReplyReceipt]) throws {
        guard !handled.isEmpty else { return }
        try kept.write { db in
            for reply in handled {
                guard let revision = reply.revision else { continue }
                try db.execute(sql: "DELETE FROM reply_changes WHERE door = ? AND key = ? AND revision = ?",
                               arguments: [reply.door.rawValue, reply.key, revision])
            }
        }
    }

    private func find(_ doors: [Door], _ matching: String, _ arguments: StatementArguments = [],
                      answers: Bool = true, changes: Bool = false) throws -> [(door: Door, row: Kept)] {
        let names = doors.map { "'\($0.rawValue)'" }.joined(separator: ", ")
        let found: [(door: Door, row: Kept)]? = try kept.read { db in
            try Row.fetchAll(db, sql: """
                SELECT door, key, digest, state, at, open, until, facts, \(answers ? "answer" : "NULL AS answer"),
                    \(changes ? "revision" : "NULL AS revision") FROM asked \(changes ? "LEFT JOIN reply_changes USING (door, key)" : "")
                WHERE door IN (\(names)) AND \(matching)
                """, arguments: arguments).compactMap { (row: Row) -> (door: Door, row: Kept)? in
                guard let door = Door(rawValue: row["door"]) else { return nil }
                return (door, Kept(key: row["key"], digest: row["digest"], state: row["state"],
                                   at: Date(timeIntervalSinceReferenceDate: row["at"]), open: row["open"],
                                   ages: (row["until"] as Double?) != nil, facts: row["facts"], answer: row["answer"], revision: row["revision"]))
            }
        }
        return found ?? []
    }

    static func put(_ db: Database, _ door: Door, _ row: Kept) throws {
        try insert(db, door, row, standing: """
            (door, key) DO UPDATE SET digest = excluded.digest, state = excluded.state, at = excluded.at, open = excluded.open,
                until = excluded.until, facts = excluded.facts, answer = excluded.answer WHERE asked.state IS NOT '\(unreadable)'
            """)
        guard db.changesCount == 1 else { throw Unreadable(door: door, key: row.key, place: relativePath) }
    }

    private static func insert(_ db: Database, _ door: Door, _ row: Kept, standing: String) throws {
        let until = row.ages && row.answer?.isEmpty == false ? row.at.timeIntervalSinceReferenceDate + answersStay : nil
        try db.execute(sql: """
            INSERT INTO asked(door, key, digest, state, at, open, until, facts, answer) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT \(standing)
            """, arguments: [door.rawValue, row.key, row.digest, row.state, row.at.timeIntervalSinceReferenceDate, row.open, until,
                             row.facts, row.answer])
    }

    static func letAnswersGo(_ db: Database) throws {
        try db.execute(sql: "UPDATE asked SET answer = '', until = NULL WHERE until < ?", arguments: [Date().timeIntervalSinceReferenceDate])
    }

    static func text(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }

    static func value<Value: Decodable>(_ text: String) throws -> Value { try JSONDecoder().decode(Value.self, from: Data(text.utf8)) }
}
