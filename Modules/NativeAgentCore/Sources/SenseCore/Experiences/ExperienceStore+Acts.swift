import Foundation
import GRDB
import NativeAgentShared
import Synchronization
// Blueprint: | `ExperienceStore+Acts.swift` | What was born since a time, by kind, kept with each new row in its place, and acts read by their ids or by everything a cause led to |

extension ExperienceStore {
    @concurrent public nonisolated func born(kinds: [Experience.Kind], after: Date, limit: Int) async throws -> Folded {
        guard !kinds.isEmpty else { return Folded() }
        try await opening()
        let (generation, kept) = held.withLock { ($0.experiences, $0.gap == nil ? $0.births[kinds] : nil) }
        let cutoff = NativeTimestampFormat.fractionalZulu(after)
        if let kept, after >= kept.after, kept.count < limit {
            return Folded(experiences: kept.rows.experiences.filter { $0.at > cutoff }, unreadable: kept.rows.unreadable.filter { $0.at > cutoff })
        }
        let marks = Array(repeating: "?", count: kinds.count).joined(separator: ",")
        var arguments = StatementArguments(kinds.map(\.rawValue))
        arguments += [cutoff, max(0, limit)]
        let rows = try readRecorded {
            try Self.foldReadable($0, matching: "experience.id IN (SELECT id FROM experience WHERE kind IN (\(marks)) AND at > ? ORDER BY at DESC LIMIT ?)",
                                  arguments: arguments, order: "experience.at, experience.rowid")
        }
        let births = CachedBirths(after: after, since: cutoff, rows: rows)
        if births.count < limit { hold(since: generation) { $0.births[kinds] = births } }
        return rows
    }

    @concurrent nonisolated func acts(causedBy cause: String, bornAfter: Date) async throws -> [Experience] {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let pool = try recordedPool()
        return try await pool.read {
            try Self.fold($0, matching: """
                experience.id IN (
                    WITH RECURSIVE caused(id) AS (
                        SELECT e.id FROM experience e WHERE e.kind = :kind AND e.at > :start
                            AND CASE WHEN json_valid(e.born) THEN
                                EXISTS (SELECT 1 FROM json_each(e.born, '$.cause') AS cause WHERE cause.value = :cause)
                            END
                        UNION
                        SELECT e.id FROM experience e JOIN caused ON e.kind = :kind AND e.at > :start
                            AND CASE WHEN json_valid(e.born) THEN
                                EXISTS (SELECT 1 FROM json_each(e.born, '$.cause') AS cause WHERE cause.value = caused.id)
                            END
                    )
                    SELECT id FROM caused)
                """, arguments: ["kind": Experience.Kind.act.rawValue, "cause": cause,
                                 "start": NativeTimestampFormat.fractionalZulu(bornAfter)])
        }
    }

    @concurrent package nonisolated func acts(_ ids: [String]) async throws -> [Experience] {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        guard !ids.isEmpty else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try await recordedPool().read {
            try Self.fold($0, matching: "experience.kind = 'act' AND experience.id IN (SELECT value FROM json_each(?))", arguments: [list])
        }
    }
}
