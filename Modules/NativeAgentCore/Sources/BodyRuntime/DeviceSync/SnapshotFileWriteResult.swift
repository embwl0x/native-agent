import Foundation
// Blueprint: | `SnapshotFileWriteResult.swift` | Snapshot file outcome with written or unchanged digest. |

enum SnapshotFileWriteResult: Equatable {
    case unchanged
    case changed(Data)
    case failed(String)
}
