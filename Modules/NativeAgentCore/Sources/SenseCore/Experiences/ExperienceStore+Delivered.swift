import Foundation
import GRDB
import NativeAgentShared
// Blueprint: | `ExperienceStore+Delivered.swift` | A return's saved batch and the time it opened, by delivery identity |

extension ExperienceStore {
    @concurrent package nonisolated func delivered(_ id: String) async throws -> (batch: Attention.Batch, at: Date)? {
        try await reading { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT \(Self.detailColumns) FROM detail WHERE once = ? AND source = ? AND kind = ?",
                                            arguments: [id, Attention.detailSource, Attention.batchKind]) else { return nil }
            let detail = Detail(row: row)
            let batch = try JSONDecoder().decode(Attention.Batch.self, from: detail.row)
            guard batch.deliveryID == id, batch.route == detail.subject else { throw LawError.reused(id) }
            return (batch, detail.at)
        }
    }
}
