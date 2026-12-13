import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+ConversationLife.swift` | Conversation life, birth queries, spoken evidence and delivery acceptance |

extension ExperienceStore {
    public func conversationLife(in conversation: String?, since step: Date?, through now: Date) throws -> (since: Date, rows: Folded) {
        let reader = try recordedPool()
        func life(_ db: Database) throws -> (since: Date, rows: Folded) {
            let end = NativeTimestampFormat.fractionalZulu(now)
            let reply = try String.fetchOne(db, sql: """
                SELECT at FROM experience WHERE kind = 'answer' AND at <= ?
                  AND json_extract(born, '$.face.words') != ''
                  AND id IN (SELECT experience_id FROM experience_address WHERE address = ? OR address IS NULL)
                ORDER BY at DESC LIMIT 1
                """, arguments: [end, conversation.map { "conversation:" + $0 }])
            let since = step ?? reply.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) ?? now.addingTimeInterval(-3600)
            let known = Thought.Outcome.allCases.map(\.rawValue)
            let evidence = Thought.Outcome.allCases.filter(\.isEvidence).map(\.rawValue)
            let start = NativeTimestampFormat.fractionalZulu(since)
            func marks(_ words: [String]) -> String { Array(repeating: "?", count: words.count).joined(separator: ",") }
            let arguments = StatementArguments([end] + evidence + [start, end, Experience.answer(run: ""), start] + known)
            let rows = try Self.foldReadable(db, matching: """
                experience.id IN (
                    WITH thoughts AS NOT MATERIALIZED (
                        SELECT id, kind, born, at, rowid, json_extract(born, '$.outcome.status') AS status
                        FROM experience WHERE kind = 'thought' AND at <= ? AND json_extract(born, '$.steeredBy') = '[]'
                    ), completed AS (
                        SELECT id, kind, born, at, rowid FROM thoughts WHERE status IN (\(marks(evidence)))
                        ORDER BY at DESC, rowid DESC LIMIT 1
                    ), recent AS (
                        SELECT id, kind, born FROM experience WHERE at > ? AND at <= ?
                          AND kind IN ('heard', 'answer', 'message', 'thought', 'happening')
                        UNION
                        SELECT id, kind, born FROM completed
                    )
                    SELECT id FROM recent
                    UNION SELECT value FROM recent, json_each(recent.born, '$.cause') WHERE recent.kind = 'answer'
                    UNION SELECT ? || json_extract(born, '$.thought.run') FROM recent WHERE kind = 'thought'
                    UNION SELECT id FROM (
                        SELECT t.id FROM thoughts t WHERE t.at <= ? AND t.status NOT IN (\(marks(known)))
                          AND t.at >= COALESCE((SELECT at FROM completed), '')
                          AND NOT EXISTS (SELECT 1 FROM completed c WHERE c.at = t.at AND c.rowid > t.rowid)
                        ORDER BY t.at DESC, t.rowid DESC LIMIT 1)
                )
                AND (experience.kind != 'happening'
                     OR (json_extract(experience.born, '$.happening.kind') IS NOT 'world'
                         AND json_extract(experience.born, '$.happening.kind') IS NOT 'self'))
                """, arguments: arguments,
                order: "experience.at DESC, experience.rowid DESC")
            return (since, rows)
        }
        if let result = try reader.read({ db in try db.tableExists("experience_address", in: "main") ? life(db) : nil }) {
            return result
        }
        opened = nil
        invalidateExperienceState()
        _ = try database()
        return try reader.read(life)
    }

    public func born(kinds: [Experience.Kind], after: Date, limit: Int) throws -> Folded {
        guard !kinds.isEmpty else { return Folded() }
        let pool = try database()
        let poolID = ObjectIdentifier(pool)
        let preStamps = Self.projectionStamps(at: path)
        let cutoff = NativeTimestampFormat.fractionalZulu(after)
        let limit = max(0, limit)
        if gap == nil, let preStamps, let cached = cachedBirths[kinds]?[limit],
           cached.poolID == poolID, cached.stamps == preStamps,
           after >= cached.after, cached.rows.experiences.count + cached.rows.unreadable.count < limit {
            return Folded(experiences: cached.rows.experiences.filter { $0.at > cutoff },
                          unreadable: cached.rows.unreadable.filter { $0.at > cutoff })
        }
        let marks = Array(repeating: "?", count: kinds.count).joined(separator: ",")
        var arguments = StatementArguments(kinds.map(\.rawValue))
        arguments += [cutoff, limit]
        let rows = try pool.read {
            try Self.foldReadable($0, matching: "experience.id IN (SELECT id FROM experience WHERE kind IN (\(marks)) AND at > ? ORDER BY at DESC LIMIT ?)",
                                  arguments: arguments, order: "experience.at, experience.rowid")
        }
        if gap == nil, let preStamps, let postStamps = Self.projectionStamps(at: path), postStamps == preStamps {
            cachedBirths[kinds, default: [:]][limit] = CachedBirth(poolID: poolID, stamps: preStamps, after: after, rows: rows)
        }
        return rows
    }

    func acts(causedBy cause: String, bornAfter: Date) async throws -> [Experience] {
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

    package func acts(_ ids: [String]) async throws -> [Experience] {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        guard !ids.isEmpty else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try await recordedPool().read {
            try Self.fold($0, matching: "experience.kind = 'act' AND experience.id IN (SELECT value FROM json_each(?))", arguments: [list])
        }
    }

    public func recentLife(after: Date?, through: Date, limit: Int, readOnly: Bool = false) async throws -> [Experience] {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        var arguments: StatementArguments = [NativeTimestampFormat.fractionalZulu(through)]
        var window = "updated_at <= ?"
        if let after {
            window += " AND updated_at > ?"
            arguments += [NativeTimestampFormat.fractionalZulu(after)]
        }
        arguments += [max(0, limit)]
        let matching = """
            experience.id IN (SELECT id FROM experience WHERE kind IN ('act', 'decision', 'run') AND \(window)
                              ORDER BY updated_at DESC, rowid DESC LIMIT ?)
            """
        let bound = arguments
        let pool = try readOnly ? recordedPool() : database()
        return try await pool.read {
            try Self.fold($0, matching: matching, arguments: bound, order: "experience.updated_at DESC, experience.rowid DESC")
        }
    }

    public func lastSpoken(in conversation: String, through: Date, readOnly: Bool = false) async throws -> Date? {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let pool = try readOnly ? recordedPool() : database()
        return try await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                WITH answers AS NOT MATERIALIZED (
                    SELECT a.address, a.born_at, a.boundary_at, a.spoken_error, e.updated_at, e.rowid AS birth_order
                    FROM experience_address a JOIN experience e ON e.id = a.experience_id
                )
                SELECT boundary_at, spoken_error, updated_at, birth_order FROM answers
                WHERE address = :address AND born_at <= :end AND boundary_at <= :through AND spoken_error IS NULL
                UNION ALL
                SELECT boundary_at, spoken_error, updated_at, birth_order FROM answers
                WHERE (address = :address OR address IS NULL) AND born_at <= :end AND spoken_error IS NOT NULL
                ORDER BY boundary_at DESC NULLS FIRST, updated_at DESC, birth_order DESC LIMIT 1
                """, arguments: ["address": "conversation:" + conversation, "end": NativeTimestampFormat.fractionalZulu(through),
                                 "through": through.timeIntervalSinceReferenceDate]) else { return nil }
            if let failure: String = row["spoken_error"] {
                throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
            }
            return Date(timeIntervalSinceReferenceDate: row["boundary_at"])
        }
    }

    static func indexSpoken(_ db: Database, id: String) throws {
        let rows = try Row.fetchAll(db, sql: """
            SELECT e.id, e.born, e.updated_at, event.seq, event.at AS accepted_at, event.event
            FROM experience e LEFT JOIN event ON event.experience_id = e.id
            WHERE e.id = ? AND CASE WHEN json_valid(e.born) THEN json_extract(e.born, '$.face.words') != '' ELSE 1 END
            ORDER BY event.seq
            """, arguments: [id])
        guard let birth = rows.first else { return }
        let at: Date?
        var failure: String?
        do { at = try deliveryAcceptance(birth, events: rows) }
        catch {
            failure = error.localizedDescription
            at = NativeTimestampFormat.parseISO8601FractionalFirst(birth["updated_at"])
        }
        try db.execute(sql: "UPDATE experience_address SET boundary_at = ?, spoken_error = ? WHERE experience_id = ?",
                       arguments: [at?.timeIntervalSinceReferenceDate, failure, id])
    }

    private static func deliveryAcceptance(_ row: Row, events: [Row]) throws -> Date? {
        var answer = try birth(row)
        var accepted: [String: Date] = [:]
        var invalid: LawError?
        for (key, delivery) in answer.owes where key.hasPrefix("deliver:") && delivery.phase == .accepted {
            if delivery.evidence != nil, let time = NativeTimestampFormat.parseISO8601FractionalFirst(answer.at) {
                accepted[key] = time
            } else {
                invalid = .unreadable(answer.id, 0, "delivery acceptance at birth lacks its evidence or readable time")
            }
        }
        for member in events {
            if let change = try replay(member, into: &answer),
               case .obligation(let key, .accepted, _, _) = change, key.hasPrefix("deliver:") {
                if let time = NativeTimestampFormat.parseISO8601FractionalFirst(member["accepted_at"]) {
                    accepted[key] = time
                } else if invalid == nil {
                    invalid = .unreadable(answer.id, member["seq"], "the delivery acceptance time is unreadable")
                }
            }
        }
        let deliveries = answer.owes.filter { $0.key.hasPrefix("deliver:") }
        guard !deliveries.isEmpty, deliveries.values.allSatisfy({ $0.phase == .accepted }) else { return nil }
        if let invalid { throw invalid }
        guard accepted.count == deliveries.count, let at = accepted.values.max() else {
            throw LawError.unreadable(answer.id, answer.sequence ?? 0, "delivery acceptance has no recorded event; repair its experience")
        }
        return at
    }
}
