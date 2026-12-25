import Foundation
import GRDB
// Blueprint: | `ExperienceStore+PlanReadings.swift` | Fold only the private allowance observations retained with model calls |

extension ExperienceStore {
    @concurrent package nonisolated func planReadings<Result: Sendable>(into initial: Result,
        _ fold: @Sendable (inout Result, Data) -> Void) async throws -> Result {
        try await reading { db in
            var result = initial
            let rows = try String.fetchCursor(db, sql: """
                SELECT row -> '$.planReading' FROM detail WHERE source = ? AND kind = 'llm.call'
                AND CASE WHEN \(Self.detailJSONValid) THEN json_type(row, '$.planReading') = 'object' END
                """, arguments: [TurnTracePersistLane.source])
            while let text = try rows.next() { fold(&result, Data(text.utf8)) }
            return result
        }
    }
}
