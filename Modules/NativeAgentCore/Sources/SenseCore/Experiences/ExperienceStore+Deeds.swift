import Foundation
import GRDB
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExperienceStore+Deeds.swift` | What each act that came off says of itself, asked of an index that holds only that, so what the agent has done is known without opening the calls it was done with |

extension ExperienceStore {
    nonisolated func readDeeds(of turns: [String]?, visit: (String, Date, [String: JSONValue]) -> Void) throws {
        var sql = "SELECT subject, at, \(Self.deed) AS payload FROM detail INDEXED BY detail_deed_at WHERE \(Self.deedStands)"
        var arguments = StatementArguments()
        if let turns {
            guard !turns.isEmpty else { return }
            sql += " AND subject IN (SELECT value FROM json_each(?))"
            arguments += [String(decoding: try JSONEncoder().encode(turns), as: UTF8.self)]
        }
        do {
            try readRecorded { db in
                let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
                while let row = try rows.next() {
                    let payload: String = row["payload"]
                    guard let fields = try JSONValue.parse(Data(payload.utf8)).objectValue else { throw CocoaError(.fileReadCorruptFile) }
                    visit(row["subject"], Date(timeIntervalSince1970: row["at"]), fields)
                }
            }
        } catch CocoaError.fileReadNoSuchFile { return }
    }

    static let deedIndex = """
        DROP INDEX IF EXISTS detail_deed;
        CREATE INDEX IF NOT EXISTS detail_deed_at ON detail(subject, at, \(deed)) WHERE \(deedStands);
        """

    private static let deedStands = """
        source = '\(TurnTracePersistLane.source)' AND kind = 'tool.dispatch' AND CASE WHEN json_valid(row, 5) THEN subject = (row ->> '$.turnId')
            AND (row ->> '$.payload.phase') = 'end' AND (row ->> '$.payload.status') = 'ok'
            AND (row ->> '$.payload.receipt.resultClass') = 'succeeded' AND json_type(row, '$.payload.receipt.preview') = 'false'
            AND json_type(row, '$.payload.receipt.model') = 'text' AND json_type(row, '$.payload.automaticOrigin') IS NULL
            AND json_type(row, '$.payload.parentId') IS NOT 'null' END
        """

    private static let deed = """
        (CASE WHEN json_valid(row, 5) THEN json_patch('{}', json_object(\(facts(["name", "phase", "status", "argKeys", "parentId"], of: "$.payload")),
            'receipt', json_object(\(facts(["id", "action", "model", "status", "resultClass", "preview"], of: "$.payload.receipt")),
                'resultReceipt', CASE json_type(row, '$.payload.receipt.resultReceipt') WHEN 'object' THEN json_object(
                    \(facts(["status", "execution", "effects", "preview", "_truncated"], of: "$.payload.receipt.resultReceipt")),
                    'result', json_object('ability_run',
                        json_object(\(facts(["id", "version"], of: "$.payload.receipt.resultReceipt.result.ability_run"))))) END))) END)
        """

    private static func facts(_ names: [String], of place: String) -> String {
        names.map { "'\($0)', row -> '\(place).\($0)'" }.joined(separator: ", ")
    }
}
