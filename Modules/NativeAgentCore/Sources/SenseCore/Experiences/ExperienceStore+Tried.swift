import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExperienceStore+Tried.swift` | Attempts in time order, from the first named failure for lessons or over all time for Desk, once however many receipts it left: the turn it was made in, whether it failed and with what code (an unlabelled failure is its own), the lessons that stood beside the agent then and the hand that answered, read from the acts themselves. What the body did by itself and what another act did inside itself is no attempt of the agent's, nor is a call that waits for the person |

extension ExperienceStore {
    package struct Tried: Sendable {
        package let action: String
        package let at: String
        package let turn: String
        package let failed: Bool
        package let code: String?
        package let lessons: Set<String>
        package let hand: String?
    }

    package struct Tries: Sendable {
        package var count = 0
        package var failed = 0
        package init() {}
    }

    package static let automaticSource = "automatic"
    package static let failureSource = "failure"
    package static let unlabelledFailure = "unlabelled failure"
    package static let lessonSource = "lesson"
    package static let handSource = "hand"

    static let failedAct = "kind = 'act' AND CASE WHEN json_valid(born) THEN json_extract(born, '$.outcome.status') END = 'failed'"

    @concurrent package nonisolated func tried(through: Date, sinceFailuresAreNamed: Bool = true, _ wanted: @Sendable (String) -> Bool) async throws -> [Tried] {
        try await reading { db in
            let first: String
            if sinceFailuresAreNamed {
                guard let at = try String.fetchOne(db, sql: """
                    SELECT at FROM experience INDEXED BY experience_failed_at WHERE \(Self.failedAct)
                      AND EXISTS (SELECT 1 FROM json_each(born, '$.evidence') WHERE json_extract(value, '$.source') = '\(Self.failureSource)')
                    ORDER BY at LIMIT 1
                    """) else { return [] }
                first = at
            } else { first = "" }
            let rows = try Row.fetchCursor(db, sql: """
                SELECT at, json_extract(born, '$.outcome.domain') AS action, json_extract(born, '$.outcome.status') AS status,
                       coalesce(json_extract(born, '$.cause[#-1]'), id) AS turn,
                       CASE WHEN json_array_length(born, '$.evidence') > 1 THEN json_extract(born, '$.evidence') END AS evidence
                FROM experience AS made WHERE kind = 'act' AND at >= ? AND at <= ? AND json_valid(born)
                  AND json_type(born, '$.outcome.domain') = 'text'
                  AND json_extract(born, '$.outcome.status') IN ('ok', 'failed')
                  AND NOT EXISTS (SELECT 1 FROM json_each(born, '$.evidence') WHERE json_extract(value, '$.source') = '\(Self.automaticSource)')
                  AND NOT EXISTS (SELECT 1 FROM experience AS around WHERE around.id = json_extract(made.born, '$.cause[0]')
                    AND around.kind = 'act' AND json_valid(around.born) AND json_extract(around.born, '$.outcome.domain') <> 'app')
                ORDER BY at, rowid
                """, arguments: [first, NativeTimestampFormat.fractionalZulu(through)])
            var attempts: [Tried] = []
            while let row = try rows.next() {
                let action: String = row["action"]
                guard wanted(action) else { continue }
                let text: String? = row["evidence"], status: String = row["status"]
                let refs = try text.map { try Self.decoder.decode([Experience.Ref].self, from: Data($0.utf8)) } ?? []
                let code = refs.first { $0.source == Self.failureSource }?.id
                guard status != "failed" || code != nil else { continue }
                attempts.append(Tried(action: action, at: row["at"], turn: row["turn"], failed: code != nil, code: code,
                             lessons: Set(refs.filter { $0.source == Self.lessonSource }.map(\.id)),
                             hand: refs.first { $0.source == Self.handSource }?.id))
            }
            return attempts
        }
    }
}
