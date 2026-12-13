import Foundation
// Blueprint: | `SnapshotFileWriteResult.swift` | Snapshot file outcome with publication bytes and candidate digest when changed. |

enum SnapshotFileWriteResult: Equatable {
    case unchanged
    case changed(Data, SnapshotFileDigest)
    case failed(String)
}
