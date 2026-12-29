import Foundation
import GRDB
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ExperienceStore+Weighings.swift` | Recent weighing inputs from their original arrivals and verified notebook revisions |

extension ExperienceStore {
    package typealias Weighing = (detail: Detail, happening: JSONValue, fields: [String: JSONValue])

    @concurrent package nonisolated func recentWeighings(epoch: UInt64, limit: Int) async throws -> [Weighing] {
        try await reading { db in
            let rows = try Row.fetchCursor(db, sql: """
                SELECT \(Self.detailColumns), (SELECT born FROM experience WHERE id = detail.subject) AS birth
                FROM detail WHERE source = ? AND kind = ? AND at >= ? AND CASE WHEN \(Self.detailJSONValid) THEN
                    coalesce(row ->> '$.epoch', '0') = ? AND
                    (json_type(row, '$.input_digest') = 'text' OR
                      (json_type(row, '$.felt.notebook') = 'object' AND json_type(row, '$.about') IS NULL))
                END ORDER BY seq DESC LIMIT ?
                """, arguments: [Attention.detailSource, Attention.weighKind,
                                 Date().timeIntervalSince1970 - Self.detailHorizon, String(epoch), limit])
            var result: [Weighing] = []
            var bytes = 0
            while let row = try rows.next() {
                try Task.checkCancellation()
                guard let birth: String = row["birth"],
                      let experience = try? Self.decoder.decode(Experience.self, from: Data(birth.utf8)),
                      var happening = experience.happening, !happening.owed,
                      let detail = try? Detail(historical: row, in: db), detail.subject == experience.id,
                      let fields = try? JSONValue.parse(detail.row).objectValue else { continue }
                if case .int(let count)? = fields["summaries"], count > 0 {
                    let changes = try String.fetchCursor(db, sql: "SELECT event FROM event WHERE experience_id = ? ORDER BY seq",
                                                         arguments: [detail.subject])
                    while happening.summaries < count, let event = try changes.next() {
                        guard let change = try? Self.decoder.decode(Change.self, from: Data(event.utf8)) else { break }
                        if case .mailSummary(let index, let text) = change { _ = happening.addSummary(text, at: index) }
                    }
                    guard happening.summaries == count else { continue }
                }
                guard let given = try? JSONValue.fromEncodable(happening) else { continue }
                bytes += detail.row.count + birth.utf8.count
                if bytes > 4 << 20 { break }
                result.append((detail, given, fields))
            }
            return result
        }
    }
}
