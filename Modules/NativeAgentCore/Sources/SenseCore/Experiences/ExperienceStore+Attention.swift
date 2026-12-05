import Foundation
import GRDB
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `ExperienceStore+Attention.swift` | Committed happenings, causal moment writes and weighing evidence |

extension ExperienceStore {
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

    func beginCausalMoment(_ born: Experience, prefix: String, result: String, baseline: String?) throws -> Bool {
        let previous = try readRecorded { db in
            try Self.fold(db, matching: """
                experience.id = (SELECT id FROM experience WHERE kind = ? AND id >= ? AND id < ?
                                 ORDER BY at DESC, rowid DESC LIMIT 1)
                """, arguments: [Experience.Kind.happening.rawValue, prefix, String(prefix.dropLast()) + ";"]).first
        }
        let last = previous?.evidence.first { $0.source == "causal-result" }?.id
        guard result != (last ?? baseline) else { return false }
        return try begin(born, durable: true)
    }

    package func consumeCausalMoment(_ moment: Experience, thought: String) throws -> Bool {
        try Task.checkCancellation()
        guard let route = moment.happening?.destination,
              let live = try experience(moment.id), live.owes[route]?.phase == .owed else { return false }
        try append([.obligation(key: route, phase: .accepted, evidence: .init(source: "thought", id: thought))],
                   to: live.id, durable: true)
        return true
    }

    /// Only committed weighing of this watch on this subject consumes its first-news floor.
    public func weighed(watch: String, subject: String) throws -> Bool {
        try database().read { db in
            guard let found = try Bool.fetchOne(db, sql: """
                SELECT EXISTS (SELECT 1 FROM detail d JOIN experience e ON e.id = d.subject
                    WHERE d.source = ? AND d.kind = ? AND json_extract(e.born, '$.happening.subject') = ?
                      AND json_extract(e.born, '$.happening.watch') = ?)
                """, arguments: [Attention.detailSource, Attention.weighKind, subject, watch]) else { throw CocoaError(.coderReadCorrupt) }
            return found
        }
    }
}
