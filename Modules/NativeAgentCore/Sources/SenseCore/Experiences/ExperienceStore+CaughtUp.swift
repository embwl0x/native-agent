import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+CaughtUp.swift` | How far the user has caught up in each conversation: a time that only moves forward and says nothing of any one matter; a record from before it starts at the user's last message in each |

extension ExperienceStore {
    static let caughtUpSchema = "CREATE TABLE IF NOT EXISTS caught_up (conversation TEXT PRIMARY KEY NOT NULL, at TEXT NOT NULL)"

    func caughtUp() throws -> [String: String] {
        try database().read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT conversation, at FROM caught_up")
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["conversation"] as String, $0["at"] as String) })
        }
    }

    func catchUp(_ conversation: String, through at: String) throws {
        try database().write { db in
            try db.execute(sql: """
                INSERT INTO caught_up (conversation, at) VALUES (?, ?)
                ON CONFLICT(conversation) DO UPDATE SET at = excluded.at WHERE excluded.at > at
                """, arguments: [conversation, at])
        }
    }

    static let caughtUpSeed = """
        INSERT OR IGNORE INTO caught_up (conversation, at)
        SELECT substr(json_extract(born, '$.owes.answer.to'), length('conversation:') + 1), max(at) FROM experience
        WHERE kind = 'heard' AND json_valid(born)
          AND json_extract(born, '$.owes.answer.to') GLOB 'conversation:?*'
          AND CASE WHEN json_type(born, '$.attribution') IS NOT NULL
              THEN coalesce(json_type(born, '$.attribution.speaker.owner'), json_type(born, '$.attribution.speaker.person')) = 'object'
              ELSE NOT EXISTS (SELECT 1 FROM json_each(born, '$.evidence') s WHERE json_extract(s.value, '$.source') = 'speaker')
                   AND EXISTS (SELECT 1 FROM json_each(born, '$.evidence') d WHERE json_extract(d.value, '$.source') = 'door'
                               AND json_extract(d.value, '$.id') IN ('chat', 'ios', 'telegram', 'slack')) END
        GROUP BY json_extract(born, '$.owes.answer.to')
        """
}
