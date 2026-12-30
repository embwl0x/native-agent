import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Attention.swift` | Committed happenings, what came back to a conversation since a time, the ones with words not yet held against what is open, and causal and own-hour moment writes |

extension ExperienceStore {
    @concurrent package nonisolated func latestMomentOccurrences(subjects: [String]) async throws -> [String: String] {
        guard !subjects.isEmpty else { return [:] }
        return try await reading { db in
            let latest = try db.cachedStatement(sql: """
                SELECT id FROM experience WHERE id >= ? AND id < ? ORDER BY at DESC, rowid DESC LIMIT 1
                """)
            var occurrences: [String: String] = [:]
            for subject in subjects {
                let bounds = Happening.causalIDBounds(oncePrefix: subject + ":")
                if let id = try String.fetchOne(latest, arguments: [bounds.lowerBound, bounds.upperBound]) {
                    occurrences[subject] = String(id.dropFirst(Happening.id(once: "").count))
                }
            }
            return occurrences
        }
    }

    @concurrent package nonisolated func lastReturnEnds(on routes: [String]) async throws -> [String: Date] {
        guard !routes.isEmpty else { return [:] }
        return try await reading { db in
            let newest = try db.cachedStatement(sql: "SELECT at FROM detail WHERE source = ? AND subject = ? AND kind = ? "
                + "AND row ->> '$.evidence.source' IS NOT ? ORDER BY seq DESC LIMIT 1")
            var ends: [String: Date] = [:]
            for route in routes {
                ends[route] = try Double.fetchOne(newest, arguments: [Attention.detailSource, route, Attention.batchEndKind, Attention.superseded])
                    .map(Date.init(timeIntervalSince1970:))
            }
            return ends
        }
    }

    @concurrent package nonisolated func committedHappenings(matching waits: [(kind: Happening.Kind, subject: String, since: String)]) async throws -> [Experience] {
        guard let earliest = waits.map({ $0.since }).min() else { return [] }
        let selectors = try JSONValue.array(waits.map {
            .object(["kind": .string($0.kind.rawValue), "subject": .string($0.subject), "since": .string($0.since)])
        }).serialize(pretty: false)
        return try await reading { db in
            try Self.fold(db, matching: """
                experience.kind = 'happening' AND experience.at > ? AND EXISTS (
                    SELECT 1 FROM json_each(?) AS wait
                    WHERE json_extract(experience.born, '$.happening.kind') = json_extract(wait.value, '$.kind')
                      AND json_extract(experience.born, '$.happening.subject') = json_extract(wait.value, '$.subject')
                      AND experience.at > json_extract(wait.value, '$.since')
                )
                """, arguments: [earliest, selectors], order: "experience.at, experience.rowid")
        }
    }

    @concurrent nonisolated func happenings(_ ids: [String], on route: String? = nil) async throws -> [Experience] {
        guard !ids.isEmpty else { return [] }
        if let kept = heldCirculation(), kept.unreadable.isEmpty {
            var missing = Set(ids), held: [String: Experience] = [:]
            for row in kept.projection where missing.remove(row.id) != nil {
                held[row.id] = row
                if missing.isEmpty { return try Self.happenings(ids, on: route, from: held) }
            }
        }
        return try await reading { try Self.happenings(ids, on: route, in: $0) }
    }

    static func happenings(_ ids: [String], on route: String?, in db: Database) throws -> [Experience] {
        guard !ids.isEmpty else { return [] }
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let rows = try fold(db, matching: "experience.id IN (SELECT value FROM json_each(?))", arguments: [list])
        var records: [String: Experience] = [:]
        for row in rows { records[row.id] = row }
        return try happenings(ids, on: route, from: records)
    }

    private static func happenings(_ ids: [String], on route: String?, from records: [String: Experience]) throws -> [Experience] {
        try ids.map { id in
            guard let row = records[id], row.id.utf8.elementsEqual(id.utf8), row.kind == .happening, let happening = row.happening,
                  route == nil || (happening.route ?? Attention.stream) == route else { throw Attention.RecordError.missingHappening(id) }
            return row
        }
    }

    package nonisolated func heardPosition(_ id: String) throws -> (at: String, row: Int64) {
        try readRecorded { db in
            guard let heard = try Row.fetchOne(db, sql: "SELECT at, rowid FROM experience WHERE id = ? AND kind = 'heard'", arguments: [id])
            else { throw CocoaError(.fileReadCorruptFile) }
            let at: String = heard["at"], row: Int64 = heard["rowid"]
            guard row > 0, NativeTimestampFormat.parseISO8601FractionalFirst(at) != nil else { throw CocoaError(.fileReadCorruptFile) }
            return (at, row)
        }
    }

    @concurrent package nonisolated func committedRows(of kinds: Set<Experience.Kind>, naming about: String?, since: String,
                                                       afterRow: Int64?) async throws -> [Experience] {
        let marks = Array(repeating: "?", count: kinds.count).joined(separator: ", ")
        var arguments = StatementArguments(kinds.map(\.rawValue).sorted())
        arguments += [since, afterRow ?? Int64.max]
        let stamp = kinds == [.decision] ? "experience.updated_at" : "experience.at"
        var matching = "experience.kind IN (\(marks)) AND (\(stamp), experience.rowid) > (?, ?)"
        if let about {
            matching += " AND (instr(experience.born, ?) > 0 OR EXISTS (SELECT 1 FROM event WHERE event.experience_id = experience.id AND instr(event.event, ?) > 0))"
            arguments += [about, about]
        }
        return try await reading { [matching, arguments] in try Self.foldReadable($0, matching: matching, arguments: arguments, order: stamp + ", experience.rowid").experiences }
    }

    @concurrent package nonisolated func thoughtsAndReports(door: String?, from: Date, through: Date) async throws -> Folded {
        try await reading {
            try Self.foldReadable($0, matching: """
                experience.at BETWEEN ? AND ? AND (experience.kind = 'thought' OR
                    (experience.kind = 'happening' AND CASE WHEN json_valid(experience.born)
                        THEN json_extract(experience.born, '$.happening.door') = ? ELSE 1 END))
                """, arguments: [NativeTimestampFormat.fractionalZulu(from), NativeTimestampFormat.fractionalZulu(through), door],
                order: "experience.at DESC, experience.rowid DESC")
        }
    }

    @concurrent package nonisolated func returned(on route: String, since: Date) async throws -> [Happening] {
        try await reading {
            try Self.fold($0, matching: """
                experience.kind = ? AND experience.at > ? AND json_extract(experience.born, '$.happening.kind') = ?
                  AND json_extract(experience.born, '$.happening.route') = ?
                """, arguments: [Experience.Kind.happening.rawValue, NativeTimestampFormat.fractionalZulu(since), Happening.Kind.returned.rawValue, route],
                order: "experience.at, experience.rowid")
        }.compactMap(\.happening)
    }

    @concurrent nonisolated func unheardHappenings(since: Date?, horizon: Date) async throws -> [Experience] {
        try await reading {
            try Self.fold($0, matching: """
                experience.id IN (
                    SELECT owed.id FROM experience AS owed
                    WHERE owed.kind = ? AND owed.at > ? AND json_extract(owed.born, '$.happening.signal') IS NULL
                      AND (json_extract(owed.born, '$.happening.kind') = ?
                           OR json_extract(owed.born, '$.happening.kind') = ? AND json_extract(owed.born, '$.happening.content') IS NOT NULL)
                      AND (owed.at > ? OR (json_extract(owed.born, '$.happening.door') = 'mail'
                           AND EXISTS (SELECT 1 FROM event WHERE event.experience_id = owed.id
                                       AND json_type(event.event, '$.mailSummary') IS NOT NULL)))
                      AND NOT EXISTS (SELECT 1 FROM detail
                                      WHERE detail.source = ? AND detail.subject = owed.id AND detail.kind = ?
                                        AND (json_extract(owed.born, '$.happening.door') != 'mail'
                                             OR coalesce(json_extract(detail.row, '$.summaries'), 0) =
                                                (SELECT count(*) FROM event WHERE event.experience_id = owed.id
                                                 AND json_type(event.event, '$.mailSummary') IS NOT NULL))))
                """, arguments: [Experience.Kind.happening.rawValue, NativeTimestampFormat.fractionalZulu(horizon),
                                 Happening.Kind.returned.rawValue, Happening.Kind.world.rawValue,
                                 since.map(NativeTimestampFormat.fractionalZulu), Attention.detailSource, Attention.heardKind], order: "experience.at, experience.rowid")
        }
    }

    @concurrent package nonisolated func deskClosingSources(handle: String, operation: String, since: Date) async throws -> [String] {
        let matches = try await reading { db in
            try Self.fold(db, matching: """
                experience.kind = ? AND experience.at >= ? AND instr(experience.born, ?) > 0
                """, arguments: [Experience.Kind.act.rawValue, NativeTimestampFormat.fractionalZulu(since), operation])
        }.filter { act in
            act.claims.contains { claim in
                claim.claim == "changed" && claim.evidence.contains(.init(source: "handle", id: handle))
                    && claim.evidence.contains(.init(source: "op_id", id: operation))
            }
        }
        guard !matches.isEmpty else { return ["unrecorded"] }
        return matches.flatMap { $0.steeredBy ?? ["unrecorded"] }
    }

    func beginHour(_ hour: Experience, moment: Experience) throws -> Experience? {
        let rows: [Experience] = try write(durable: true, moved: { $0 }) { db in
            guard let saved = try Self.begin(moment, in: db) else { return [] }
            guard let taken = try Self.begin(hour, in: db) else { throw LawError.reused(hour.id) }
            return [saved, taken]
        }
        return rows.first
    }

    func beginCausalMoment(_ born: Experience, oncePrefix: String, result: String, baseline: String?) throws -> Experience? {
        let bounds = Happening.causalIDBounds(oncePrefix: oncePrefix)
        let previous = try readRecorded { db in
            try Self.fold(db, matching: """
                experience.id = (SELECT id FROM experience WHERE kind = ? AND id >= ? AND id < ?
                                 ORDER BY at DESC, rowid DESC LIMIT 1)
                """, arguments: [Experience.Kind.happening.rawValue, bounds.lowerBound, bounds.upperBound]).first
        }
        let last = previous?.evidence.first { $0.source == "causal-result" }?.id
        guard result != (last ?? baseline) else { return nil }
        return try insertExperience(born, durable: true)
    }
}
