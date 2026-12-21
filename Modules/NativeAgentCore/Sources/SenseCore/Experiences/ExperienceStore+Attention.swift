import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Attention.swift` | Committed happenings and causal moment writes |

extension ExperienceStore {
    package func latestMomentOccurrences(subjects: [String]) throws -> [String: String] {
        guard !subjects.isEmpty else { return [:] }
        return try database().read { db in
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

    package func committedHappenings(matching waits: [(kind: Happening.Kind, subject: String, since: String)]) throws -> [Experience] {
        guard let earliest = waits.map({ $0.since }).min() else { return [] }
        let selectors = try JSONValue.array(waits.map {
            .object(["kind": .string($0.kind.rawValue), "subject": .string($0.subject), "since": .string($0.since)])
        }).serialize(pretty: false)
        return try database().read { db in
            let ids = try String.fetchAll(db, sql: """
                SELECT e.id FROM experience e
                WHERE e.kind = 'happening' AND e.at > ? AND EXISTS (
                    SELECT 1 FROM json_each(?) AS wait
                    WHERE json_extract(e.born, '$.happening.kind') = json_extract(wait.value, '$.kind')
                      AND json_extract(e.born, '$.happening.subject') = json_extract(wait.value, '$.subject')
                      AND e.at > json_extract(wait.value, '$.since')
                ) ORDER BY e.at, e.rowid
                """, arguments: [earliest, selectors])
            return try ids.map { id in
                guard let row = try Self.fold(db, matching: "experience.id = ?", arguments: [id]).first else {
                    throw Attention.RecordError.missingHappening(id)
                }
                return row
            }
        }
    }

    package func deskClosingSources(handle: String, operation: String, since: Date) throws -> [String] {
        let matches = try database().read { db in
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

    func beginCausalMoment(_ born: Experience, oncePrefix: String, result: String, baseline: String?) throws -> Bool {
        let bounds = Happening.causalIDBounds(oncePrefix: oncePrefix)
        let previous = try readRecorded { db in
            try Self.fold(db, matching: """
                experience.id = (SELECT id FROM experience WHERE kind = ? AND id >= ? AND id < ?
                                 ORDER BY at DESC, rowid DESC LIMIT 1)
                """, arguments: [Experience.Kind.happening.rawValue, bounds.lowerBound, bounds.upperBound]).first
        }
        let last = previous?.evidence.first { $0.source == "causal-result" }?.id
        guard result != (last ?? baseline) else { return false }
        return try begin(born, durable: true)
    }
}
