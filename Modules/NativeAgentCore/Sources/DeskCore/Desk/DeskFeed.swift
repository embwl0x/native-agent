import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskFeed.swift` | The Desk fold and journal counts held between writes |

struct DeskFeed: Sendable {
    let base: DeskCompactionBase?
    private(set) var fileOpCount: Int
    private(set) var integrity: SnapshotTailOpLog.OpLogIntegrity
    private(set) var reduction: DeskStore.Reduction
    private(set) var state: DeskState

    init(base: DeskCompactionBase?, ops: [DeskOp], fileOpCount: Int, integrity: SnapshotTailOpLog.OpLogIntegrity = .clean) {
        self.base = base
        self.fileOpCount = fileOpCount
        self.integrity = integrity
        reduction = DeskStore.Reduction(base: base, ops)
        state = reduction.state
    }

    mutating func append(_ saved: [DeskOp]) {
        fileOpCount += saved.count
        integrity = integrity.appendingRows(saved.count)
        reduction.apply(saved[...])
        state = reduction.state
    }

    var compactionRowCount: Int { integrity.feedRowCount(decodedCount: fileOpCount) }

    var maxCommittedTs: String? { reduction.maxCommittedTs }
}
