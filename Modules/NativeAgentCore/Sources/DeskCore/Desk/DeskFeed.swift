import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskFeed.swift` | Load Desk feed integrity and availability |

/// Pair base and following tail; count physical rows before prefix-drop so compaction tracks actual size.
struct DeskFeed: Sendable {
    let base: DeskCompactionBase?
    var ops: [DeskOp]
    var fileOpCount: Int
    var integrity: SnapshotTailOpLog.OpLogIntegrity = .clean

    /// Undecodable rows still consume feed space.
    var compactionRowCount: Int { integrity.feedRowCount(decodedCount: fileOpCount) }

    mutating func noteAppendedRows(_ count: Int) {
        fileOpCount += count
        integrity = integrity.appendingRows(count)
    }

    /// Floor commits on both base and tail so another writer cannot stamp behind compacted operations.
    var maxCommittedTs: String? {
        let tailMax = ops.map(\.ts).max()
        let baseTs: String? = base.flatMap { $0.state.generatedTs.isEmpty ? nil : $0.state.generatedTs }
        switch (tailMax, baseTs) {
        case let (t?, b?): return max(t, b)
        case let (t?, nil): return t
        case let (nil, b?): return b
        default: return nil
        }
    }
}
