import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+Exchanges.swift` | Which saved exchanges are the user's or the agent's own, answered and steered by no one else, checked against the heard and answer records for their projected turns |

extension ExperienceStore {
    @concurrent package nonisolated func cleanExchanges(_ heardOf: [String: String]) async throws -> Set<String> {
        guard !heardOf.isEmpty else { return [] }
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let heard = Set(heardOf.values)
        let clean = ["h", "a"].map { "json_type(\($0).born, '$.steeredBy') = 'array' AND json_array_length(\($0).born, '$.steeredBy') = 0" }
        return try await recordedPool().read { db -> Set<String> in
            let ids = String(decoding: try JSONEncoder().encode(heard.sorted()), as: UTF8.self)
            let own = try Set(String.fetchAll(db, sql: """
                SELECT id FROM experience h WHERE h.kind = 'heard' AND h.id IN (SELECT value FROM json_each(?))
                  AND CASE WHEN NOT json_valid(h.born) THEN 0
                           WHEN json_type(h.born, '$.attribution') IS NOT NULL
                           THEN 'object' IN (json_type(h.born, '$.attribution.speaker.owner'), json_type(h.born, '$.attribution.speaker.myself')) AND \(clean[0])
                           ELSE \(clean[0]) AND NOT EXISTS (SELECT 1 FROM json_each(h.born, '$.evidence') AS s
                                                          WHERE s.type = 'object' AND json_extract(s.value, '$.source') = 'speaker')
                                AND EXISTS (SELECT 1 FROM json_each(h.born, '$.evidence') AS d
                                            WHERE d.type = 'object' AND json_extract(d.value, '$.source') = 'door'
                                              AND json_extract(d.value, '$.id') IN ('chat', 'ios')) END
                """, arguments: [ids]))
            guard !own.isEmpty else { return [] }
            var answered: Set<String> = [], steered: Set<String> = []
            let answers = try Row.fetchCursor(db, sql: """
                SELECT cause.value AS heard, a.open AS open,
                       coalesce(CASE WHEN json_valid(a.born) THEN \(clean[1]) END, 0) AS clean
                FROM experience a, json_each(CASE WHEN json_valid(a.born) AND json_type(a.born, '$.cause') = 'array'
                                             THEN a.born ELSE '{"cause":[]}' END, '$.cause') AS cause
                WHERE a.kind = 'answer'
                  AND \(Self.answerCauseKey) IN (SELECT value FROM json_each(:ids) UNION ALL SELECT '')
                  AND cause.value IN (SELECT value FROM json_each(:ids))
                """, arguments: ["ids": ids])
            while let row = try answers.next() {
                guard let heard: String = row["heard"] else { continue }
                let unsteered: Bool = row["clean"], open: Bool = row["open"]
                if !unsteered { steered.insert(heard) } else if !open { answered.insert(heard) }
            }
            return Set(heardOf.compactMap { key, id in
                own.contains(id) && answered.contains(id) && !steered.contains(id) ? key : nil
            })
        }
    }
}
