import Foundation
import GRDB
import PersistenceCore
import SenseCore
// Blueprint: | `PhoneReceipts.swift` | `PhoneReceipts`: what became of everything sent to and heard from a phone, one saved row for each message or alert, found by its own names (`RowStore`); the earlier file of all of them is taken over whole, every line in its order |

struct PhoneReceipts: Sendable {
    typealias Receipt = iCloudBridge.ChatDeliveryReceipt

    static let relativePath = ForPerson.phoneReceipts
    private static let shape = RowStore.Shape(table: "receipt", schema: """
        CREATE TABLE receipt(seq INTEGER PRIMARY KEY, message TEXT, event TEXT, direction TEXT NOT NULL,
            correlation TEXT, session TEXT, row TEXT NOT NULL);
        CREATE INDEX receipt_message ON receipt(message, direction) WHERE message IS NOT NULL;
        CREATE INDEX receipt_event ON receipt(event, direction) WHERE event IS NOT NULL;
        CREATE INDEX receipt_correlation ON receipt(correlation) WHERE correlation IS NOT NULL;
        CREATE INDEX receipt_session ON receipt(session) WHERE session IS NOT NULL;
        """, earlier: "chat_delivery_receipts.jsonl") { bytes, db in
        guard bytes.isEmpty || bytes.last == 0x0A else { throw CocoaError(.fileReadCorruptFile) }
        for line in bytes.split(separator: 0x0A) { try insert(db, try receipt(Data(line))) }
    }

    static func url(dataRoot: URL) -> URL { dataRoot.appendingPathComponent(relativePath) }
    static func at(_ dataRoot: URL) -> PhoneReceipts { PhoneReceipts(kept: RowStore.at(url(dataRoot: dataRoot), shape)) }

    private let kept: RowStore

    @concurrent func record(_ receipt: Receipt) async throws {
        try kept.write { db in
            guard let known = try Self.first(db, "message", receipt.fields["messageId"], receipt.fields["direction"]) else {
                return try Self.insert(db, receipt)
            }
            let settled: [ChatDeliveryReceiptStatus] = [.acceptedByTransport, .confirmedByPeer, .deliveredToMac]
            guard !settled.contains(known.receipt.status) || receipt.status == .confirmedByPeer else { return }
            try Self.update(db, known.seq, (known.receipt.fields.merging(receipt.fields) { _, new in new }, receipt.status))
        }
    }

    @concurrent func confirm(_ receipt: Receipt, saying fields: [String: JSONValue]) async throws {
        try kept.write { db in
            guard let known = try Self.first(db, "event", receipt.fields["eventId"], receipt.fields["direction"], newest: true) else {
                return try Self.insert(db, receipt)
            }
            try Self.update(db, known.seq, (known.receipt.fields.merging(fields) { _, new in new }, receipt.status))
        }
    }

    @concurrent func about(correlation: String) async throws -> [Receipt] {
        try kept.read { try Self.rows($0, "correlation = ? ORDER BY seq", [correlation]).map { $0.receipt } } ?? []
    }

    @concurrent func newestFirst(session: String) async throws -> [Receipt] {
        try kept.read { try Self.rows($0, "session = ? ORDER BY seq DESC", [session]).map { $0.receipt } } ?? []
    }

    private static func receipt(_ row: Data) throws -> Receipt {
        guard case .object(var fields) = try JSONValue.parse(row),
              case .string(let word)? = fields.removeValue(forKey: "status"), let status = ChatDeliveryReceiptStatus(rawValue: word),
              case .string(let direction)? = fields["direction"], ["mac_to_ios", "ios_to_mac"].contains(direction),
              case .string(let kind)? = fields["kind"] else { throw CocoaError(.fileReadCorruptFile) }
        if direction == "mac_to_ios", iCloudBridge.isRetainedChatReply(kind: kind, canonicalRun: fields["canonicalAnswerRunId"]?.stringValue) {
            guard status != .deliveredToMac,
                  case .string(let correlation)? = fields["correlationId"], !correlation.isEmpty,
                  case .string(let identity) = fields["assistantRunId"] ?? fields["correlationId"] ?? .null,
                  !identity.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        }
        return (fields, status)
    }

    private static func rows(_ db: Database, _ matching: String, _ arguments: StatementArguments) throws -> [(seq: Int64, receipt: Receipt)] {
        try Row.fetchAll(db, sql: "SELECT seq, row FROM receipt WHERE " + matching, arguments: arguments).map { found in
            let text: String = found["row"]
            return (found["seq"], try receipt(Data(text.utf8)))
        }
    }

    private static func first(_ db: Database, _ column: String, _ name: JSONValue?, _ direction: JSONValue?,
                              newest: Bool = false) throws -> (seq: Int64, receipt: Receipt)? {
        guard let name = name?.stringValue, let direction = direction?.stringValue else { return nil }
        return try rows(db, "\(column) = ? AND direction = ? ORDER BY seq \(newest ? "DESC" : "ASC") LIMIT 1", [name, direction]).first
    }

    private static func columns(_ receipt: Receipt) throws -> [String?] {
        var fields = receipt.fields
        fields["status"] = .string(receipt.status.rawValue)
        return ["messageId", "eventId", "direction", "correlationId", "sessionId"].map { fields[$0]?.stringValue }
            + [try JSONValue.object(fields).serialize(pretty: false)]
    }

    private static func insert(_ db: Database, _ receipt: Receipt) throws {
        try db.execute(sql: "INSERT INTO receipt(message, event, direction, correlation, session, row) VALUES(?, ?, ?, ?, ?, ?)",
                       arguments: StatementArguments(try columns(receipt)))
    }

    private static func update(_ db: Database, _ seq: Int64, _ receipt: Receipt) throws {
        try db.execute(sql: """
            UPDATE receipt SET message = ?, event = ?, direction = ?, correlation = ?, session = ?, row = ? WHERE seq = \(seq)
            """, arguments: StatementArguments(try columns(receipt)))
    }
}
