import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentConversationStore+TakeOver.swift` | The rows made once, whole or not at all, from the four files the conversations, those let go, the live view and the read marks stood in; every word is taken as it was, and the files stay as they were |

extension AgentConversationStore {
    static let earlierFiles = ["agents/conversations.json", "agents/conversations-dropped.jsonl", "agents/conversation-live.json",
                               "agents/reply-reads.json"]

    static func shape(_ root: URL) -> RowStore.Shape {
        RowStore.Shape(table: "conversation", schema: """
            CREATE TABLE conversation(seq INTEGER PRIMARY KEY, id TEXT NOT NULL, gone INTEGER NOT NULL, row BLOB NOT NULL);
            CREATE UNIQUE INDEX conversation_id ON conversation(id) WHERE NOT gone;
            CREATE TABLE exchange(conversation TEXT NOT NULL, id TEXT NOT NULL, place INTEGER NOT NULL, row BLOB NOT NULL,
                PRIMARY KEY(conversation, id));
            CREATE TABLE fetched(session TEXT NOT NULL, request TEXT NOT NULL, run TEXT NOT NULL, at REAL NOT NULL, final INTEGER,
                digest TEXT, bytes TEXT, characters TEXT, PRIMARY KEY(session, request, run));
            """) { db in try takeOver(root, into: db) }
    }

    private struct Earlier: Decodable {
        let row: AgentConversationRecord

        private enum Key: String, CodingKey { case releasing }

        init(from decoder: any Decoder) throws {
            var row = try AgentConversationRecord(from: decoder)
            let left = try decoder.container(keyedBy: Key.self).decodeIfPresent([AgentConversationExchange].self, forKey: .releasing) ?? []
            let kept = Set((row.exchanges ?? []).map(\.id))
            if !left.isEmpty { row.exchanges = left.filter { !kept.contains($0.id) } + (row.exchanges ?? []) }
            for index in row.exchanges?.indices ?? 0..<0 { row.exchanges?[index].words = .look }
            self.row = row
        }
    }

    private struct Readable<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: any Decoder) {
            do { value = try Value(from: decoder) }
            catch {
                nativeLog("AgentConversationStore: one entry does not read and stays in its file: %@", String(describing: error))
                value = nil
            }
        }
    }

    private static func takeOver(_ root: URL, into db: Database) throws {
        let files = earlierFiles.map { root.appendingPathComponent($0) }
        var rows = try saved(files[0]).map { try JSONDecoder().decode([Earlier].self, from: $0).map(\.row) } ?? []
        for row in rows where UUID(uuidString: row.id) == nil || UUID(uuidString: row.operationID) == nil || row.scopeSessionID.isEmpty
            || row.operationStartedAt == nil {
            throw Failure(message: "Conversation \(row.id) in \(files[0].path) has lost its identity or its start. The file was kept as it is.")
        }
        guard Set(rows.map(\.id)).count == rows.count else {
            throw Failure(message: "\(files[0].path) names one conversation twice. The file was kept as it is.")
        }
        wearTakenNames(&rows)
        let dates = JSONDecoder()
        dates.dateDecodingStrategy = .iso8601
        let live = try saved(files[2]).map { try decoded($0, as: [String: Readable<AgentConversationLive>].self, by: dates, in: files[2]) ?? [:] }?.compactMapValues(\.value) ?? [:]
        for index in rows.indices where ["sending", "waiting"].contains(rows[index].phase) {
            let message = rows[index].readInput?["message_id"]?.stringValue.map { rows[index].agent + ":" + $0.lowercased() }
            guard let entry = message.flatMap({ live[$0] }) ?? live[rows[index].id],
                  entry.operationID == nil || entry.operationID == rows[index].operationID else { continue }
            rows[index].live = entry
        }
        for row in rows { try put(row, was: nil, in: db) }
        for line in try saved(files[1])?.split(separator: 0x0A) ?? [] {
            let id = (try? JSONValue.parse(Data(line)))?.objectValue?["id"]?.stringValue ?? UUID().uuidString.lowercased()
            try db.execute(sql: "INSERT INTO conversation(id, gone, row) VALUES (?, 1, ?)", arguments: [id, Data(line)])
        }
        let reads = try saved(files[3]).map { try decoded($0, as: [Readable<ContactReplyReads.Read>].self, by: JSONDecoder(), in: files[3]) ?? [] }?.compactMap(\.value) ?? []
        for read in reads { try ContactReplyReads.put(read, in: db) }
    }

    private static func saved(_ file: URL) throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch let error as CocoaError where error.isFileAbsent { return nil }
    }

    private static func decoded<Value: Decodable>(_ data: Data, as type: Value.Type, by decoder: JSONDecoder, in file: URL) throws -> Value? {
        do { return try decoder.decode(type, from: data) }
        catch let error as DecodingError {
            nativeLog("AgentConversationStore: %@ does not read, so nothing was taken from it; it stays there: %@", file.path, String(describing: error))
            return nil
        }
    }
}
