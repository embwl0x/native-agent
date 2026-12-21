import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+ConversationLife.swift` | Conversation life and candidate act effects in one snapshot, indexed exchange checks, spoken evidence, silent thought boundaries and delivery acceptance through the shared fold |

extension ExperienceStore {
    public func conversationLife(in conversations: [String], since step: Date?, through now: Date,
                                 includeActs: Bool) throws -> (since: Date, rows: Folded, acts: Folded) {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let reader = try recordedPool()
        func life(_ db: Database) throws -> (since: Date, rows: Folded, acts: Folded) {
            let end = NativeTimestampFormat.fractionalZulu(now)
            let addresses = String(decoding: try JSONEncoder().encode(conversations.map { "conversation:" + $0 }), as: UTF8.self)
            var sinceArguments: StatementArguments = ["end": end, "addresses": addresses]
            var silent = ""
            if conversations.contains(Attention.stream) {
                sinceArguments += ["mind": Self.mindAddress]
                silent = """
                    UNION ALL
                    SELECT id, at, rowid, json_extract(born, '$.lifeReading.elsewhereThrough') FROM experience
                    WHERE id IN (\(Self.silentReading("elsewhereThrough")))
                    """
            }
            let since = try step ?? Row.fetchOne(db, sql: """
                SELECT id, through_at FROM (
                    SELECT id, at, rowid AS birth_order, COALESCE(json_extract(born, '$.lifeReading.elsewhereThrough'), at) AS through_at
                    FROM experience WHERE kind = 'answer' AND at <= :end
                      AND json_extract(born, '$.face.words') != ''
                      AND (json_type(born, '$.lifeReading') IS NULL OR json_extract(born, '$.lifeReading.elsewhereThrough') IS NOT NULL)
                      AND id IN (SELECT experience_id FROM experience_address WHERE address IN (SELECT value FROM json_each(:addresses)) OR address IS NULL)
                    \(silent))
                ORDER BY at DESC, birth_order DESC LIMIT 1
                """, arguments: sinceArguments).map(Self.readingTime) ?? now.addingTimeInterval(-3600)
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
            let acts = includeActs ? try Self.actCandidates(db, after: start, through: end) : Folded()
            return (since, rows, acts)
        }
        if let result = try reader.read({ db in try db.tableExists("experience_address", in: "main") ? life(db) : nil }) {
            return result
        }
        opened = nil
        invalidateExperienceState()
        _ = try database()
        return try reader.read(life)
    }

    private static func actCandidates(_ db: Database, after start: String, through end: String) throws -> Folded {
        try foldReadable(db, matching: """
            experience.kind = 'act' AND experience.at > ? AND experience.at <= ?
            AND CASE
                WHEN event.seq IS NOT NULL OR NOT json_valid(born) THEN 1
                WHEN json_extract(born, '$.kind') = 'act'
                  AND json_type(born, '$.id') = 'text' AND json_extract(born, '$.id') = experience.id
                  AND json_type(born, '$.at') = 'text' AND json_extract(born, '$.at') = experience.at
                  AND json_type(born, '$.outcome.status') = 'text' AND json_type(born, '$.outcome.domain') = 'text'
                  AND COALESCE(json_extract(born, '$.outcome.effects'), 'none') IN ('none', 'unknown')
                  AND json_type(born, '$.outcome.at') IS NULL
                  AND json_array_length(born, '$.evidence') = 1
                  AND json_type(born, '$.evidence[0].id') = 'text' AND json_type(born, '$.evidence[0].source') = 'text'
                  AND json_type(born, '$.cause') = 'array' AND json_type(born, '$.steeredBy') = 'array'
                  AND NOT EXISTS (SELECT 1 FROM json_each(born, '$.cause') WHERE type != 'text')
                  AND NOT EXISTS (SELECT 1 FROM json_each(born, '$.steeredBy') WHERE type != 'text')
                  AND json_remove(born, '$.at', '$.cause', '$.evidence', '$.id', '$.kind', '$.outcome', '$.steeredBy')
                      = '{"addressedTo":[],"claims":[],"owes":{}}'
                THEN 0 ELSE 1 END
            """, arguments: [start, end], order: "experience.at, experience.rowid")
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

    package func unsteeredThoughts(_ ids: [String]) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try await recordedPool().read {
            try Set(String.fetchAll($0, sql: """
                SELECT id FROM experience WHERE kind = 'thought' AND json_valid(born)
                  AND json_type(born, '$.steeredBy') = 'array' AND json_array_length(born, '$.steeredBy') = 0
                  AND id IN (SELECT value FROM json_each(?))
                """, arguments: [list]))
        }
    }

    package func ownersCleanExchanges(_ exchanges: Set<String>) async throws -> Set<String> {
        guard !exchanges.isEmpty else { return [] }
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let requested = Dictionary(uniqueKeysWithValues: exchanges.compactMap { key -> (Experience.Ref, String)? in
            guard let slash = key.firstIndex(of: "/"), slash != key.startIndex, key.index(after: slash) != key.endIndex else { return nil }
            return (.init(source: "chat/messages/\(key[..<slash]).jsonl", id: String(key[key.index(after: slash)...])), key)
        })
        guard !requested.isEmpty else { return [] }
        let sources = Set(requested.keys.map(\.source))
        let list = String(decoding: try JSONEncoder().encode(sources.sorted()), as: UTF8.self)
        let messageIDs = Set(requested.keys.map { $0.id.precomposedStringWithCanonicalMapping })
        let messages = String(decoding: try JSONEncoder().encode(messageIDs.sorted()), as: UTF8.self)
        let clean = ["h", "a"].map { "json_type(\($0).born, '$.steeredBy') = 'array' AND json_array_length(\($0).born, '$.steeredBy') = 0" }
        return try await recordedPool().read { db -> Set<String> in
            var heardOf: [String: Set<String>] = [:]
            let links = try Row.fetchCursor(db, sql: """
                SELECT json_extract(ev.value, '$.source') AS source, json_extract(ev.value, '$.id') AS id,
                       CASE WHEN x.kind = 'heard' THEN x.id
                            WHEN json_type(x.born, '$.cause') = 'array' AND json_array_length(x.born, '$.cause') = 1
                            THEN json_extract(x.born, '$.cause[0]') END AS heard
                FROM experience x, json_each(CASE WHEN json_valid(x.born) AND json_type(x.born, '$.evidence') = 'array'
                                             THEN x.born ELSE '{}' END, '$.evidence') AS ev
                WHERE x.kind IN ('heard', 'answer') AND ev.type = 'object'
                  AND \(Self.transcriptMessageKey) IN (SELECT value FROM json_each(:messages) UNION ALL SELECT '')
                  AND json_extract(ev.value, '$.source') IN (SELECT value FROM json_each(:sources))
                """, arguments: ["messages": messages, "sources": list])
            while let row = try links.next() {
                guard let source: String = row["source"], let id: String = row["id"],
                      let key = requested[Experience.Ref(source: source, id: id)] else { continue }
                let heard: String? = row["heard"]
                heardOf[key, default: []].insert(heard ?? "")
            }
            let heard = Set(heardOf.values.joined()).subtracting([""])
            guard !heard.isEmpty else { return [] }
            let ids = String(decoding: try JSONEncoder().encode(heard.sorted()), as: UTF8.self)
            let owners = try Set(String.fetchAll(db, sql: """
                SELECT id FROM experience h WHERE h.kind = 'heard' AND h.id IN (SELECT value FROM json_each(?))
                  AND CASE WHEN NOT json_valid(h.born) THEN 0
                           WHEN json_type(h.born, '$.attribution') IS NOT NULL
                           THEN json_type(h.born, '$.attribution.speaker.owner') = 'object' AND \(clean[0])
                           ELSE \(clean[0]) AND NOT EXISTS (SELECT 1 FROM json_each(h.born, '$.evidence') AS s
                                                          WHERE s.type = 'object' AND json_extract(s.value, '$.source') = 'speaker')
                                AND EXISTS (SELECT 1 FROM json_each(h.born, '$.evidence') AS d
                                            WHERE d.type = 'object' AND json_extract(d.value, '$.source') = 'door'
                                              AND json_extract(d.value, '$.id') IN ('chat', 'ios')) END
                """, arguments: [ids]))
            guard !owners.isEmpty else { return [] }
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
            return exchanges.filter { key in
                guard let linked = heardOf[key] else { return false }
                return linked.allSatisfy { owners.contains($0) && answered.contains($0) && !steered.contains($0) }
            }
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

    private static func readingTime(_ row: Row) throws -> Date {
        guard let text = try? row.decode(String.self, forColumn: "through_at"),
              let time = NativeTimestampFormat.parseISO8601FractionalFirst(text) else {
            throw LawError.unreadable(row["id"], 0, "the recent-life reading time is unreadable")
        }
        return time
    }

    public func lastSpoken(in conversation: String, through: Date, readOnly: Bool = false, forRecentActs: Bool = false) async throws -> Date? {
        if let gap { throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: gap]) }
        let pool = try readOnly ? recordedPool() : database()
        var arguments: StatementArguments = ["address": "conversation:" + conversation, "end": NativeTimestampFormat.fractionalZulu(through),
                                             "through": through.timeIntervalSinceReferenceDate, "reading": forRecentActs]
        let mind = forRecentActs && conversation == Attention.stream
        if mind { arguments += ["mind": Self.mindAddress] }
        let silent = !mind ? "" : """
                UNION ALL
                SELECT boundary_ms / 1000.0, boundary_ms, NULL, updated_at, rowid, id, through_at FROM (
                    SELECT (CAST(strftime('%s', at) AS INTEGER) - 978307200) * 1000 + CAST(round(strftime('%f', at) * 1000) AS INTEGER) % 1000 AS boundary_ms,
                           updated_at, rowid, id, json_extract(born, '$.lifeReading.actsThrough') AS through_at
                    FROM experience WHERE id IN (\(Self.silentReading("actsThrough"))))
                """
        let bound = arguments
        return try await pool.read { db in
            guard let row = try Row.fetchOne(db, sql: """
                WITH answers AS NOT MATERIALIZED (
                    SELECT a.address, a.born_at, a.boundary_at, a.spoken_error, e.updated_at, e.rowid AS birth_order, e.id, e.born,
                           json_extract(e.born, '$.lifeReading.actsThrough') AS through_at
                    FROM experience_address a JOIN experience e ON e.id = a.experience_id
                )
                SELECT boundary_at, CAST(round(boundary_at * 1000) AS INTEGER) AS boundary_ms, spoken_error, updated_at, birth_order, id, through_at
                FROM answers WHERE address = :address AND born_at <= :end AND boundary_at <= :through AND spoken_error IS NULL
                  AND (NOT :reading OR json_type(born, '$.lifeReading') IS NULL OR through_at IS NOT NULL)
                UNION ALL
                SELECT boundary_at, CAST(round(boundary_at * 1000) AS INTEGER), spoken_error, updated_at, birth_order, id, NULL AS through_at
                FROM answers WHERE (address = :address OR address IS NULL) AND born_at <= :end AND spoken_error IS NOT NULL
                \(silent)
                ORDER BY boundary_ms DESC NULLS FIRST, updated_at DESC, birth_order DESC LIMIT 1
                """, arguments: bound) else { return nil }
            if let failure: String = row["spoken_error"] {
                throw NSError(domain: "Experiences", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
            }
            if forRecentActs, !(row["through_at"] as DatabaseValue).isNull { return try Self.readingTime(row) }
            return Date(timeIntervalSinceReferenceDate: row["boundary_at"])
        }
    }

    private static let mindAddress = "conversation:" + Attention.stream

    private static func silentReading(_ boundary: String) -> String {
        let evidence = Thought.Outcome.allCases.filter(\.isEvidence).map { "'" + $0.rawValue + "'" }.joined(separator: ",")
        let unsteered = { (row: String) in
            "json_type(\(row).born, '$.steeredBy') = 'array' AND json_array_length(\(row).born, '$.steeredBy') = 0"
        }
        return """
            SELECT s.id FROM experience_address a JOIN experience t ON t.id = a.experience_id AND t.kind = 'thought'
            JOIN experience s ON s.id = '\(Experience.answer(run: ""))' || json_extract(t.born, '$.thought.run')
            WHERE a.address = :mind AND a.born_at <= :end AND s.at <= :end AND s.kind = 'answer' AND json_extract(s.born, '$.face') IS NULL
              AND json_extract(t.born, '$.outcome.status') IN (\(evidence)) AND \(unsteered("t")) AND \(unsteered("s"))
              AND json_extract(s.born, '$.lifeReading.\(boundary)') IS NOT NULL
            ORDER BY s.at DESC, s.rowid DESC LIMIT 1
            """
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
        var fold = RecordFold(try birth(row))
        var accepted: [String: Date] = [:]
        var invalid: LawError?
        for (key, delivery) in fold.experience.owes where key.hasPrefix("deliver:") && delivery.phase == .accepted {
            if delivery.evidence != nil, let time = NativeTimestampFormat.parseISO8601FractionalFirst(fold.experience.at) {
                accepted[key] = time
            } else {
                invalid = .unreadable(fold.experience.id, 0, "delivery acceptance at birth lacks its evidence or readable time")
            }
        }
        for member in events {
            if let change = try fold.replay(member),
               case .obligation(let key, .accepted, _, _) = change, key.hasPrefix("deliver:") {
                if let time = NativeTimestampFormat.parseISO8601FractionalFirst(member["accepted_at"]) {
                    accepted[key] = time
                } else if invalid == nil {
                    invalid = .unreadable(fold.experience.id, member["seq"], "the delivery acceptance time is unreadable")
                }
            }
        }
        let deliveries = fold.experience.owes.filter { $0.key.hasPrefix("deliver:") }
        guard !deliveries.isEmpty, deliveries.values.allSatisfy({ $0.phase == .accepted }) else { return nil }
        if let invalid { throw invalid }
        guard accepted.count == deliveries.count, let at = accepted.values.max() else {
            throw LawError.unreadable(fold.experience.id, fold.experience.sequence ?? 0, "delivery acceptance has no recorded event; repair its experience")
        }
        return at
    }
}
