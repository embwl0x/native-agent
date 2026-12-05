import Foundation
import PersistenceCore
// Blueprint: | `MacSnapshotUnavailable.swift` | Return an unavailable screen snapshot's receipt without publishing |

struct MacSnapshotUnavailable: Error {
    let result: MacControlResult
    static func result(for error: Error) -> MacControlResult {
        if let capture = error as? MacSnapshotUnavailable { return capture.result }
        return MacControlResult(ok: false, action: "screen", output: .object([
            "error": .string(error.localizedDescription),
        ]), error: "snapshot_read_failed", durationMs: 0)
    }
}
