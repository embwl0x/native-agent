import Foundation
import MindCore
// Blueprint: | `REMPinRebuildCoalescer.swift` | Coalesce REM pin rebuild requests |

/// Coalesce GROWTH.md writes without a timer; writes during rebuilding request another pass.
actor REMPinRebuildCoalescer {
    static let shared = REMPinRebuildCoalescer()

    private var rebuilding = false
    private var changedAgain = false

    func requestRebuild(dataRoot: URL) async {
        guard !rebuilding else {
            changedAgain = true
            return
        }
        rebuilding = true
        defer { rebuilding = false }
        repeat {
            changedAgain = false
            await Task.detached(priority: .utility) { [dataRoot] in
                do {
                    try REMConsolidator.emitREMPinsIndex(dataRoot: dataRoot)
                } catch {
                    nativeLog("[rem-pins] rebuild after a persona write failed: %@",
                          String(describing: error))
                }
            }.value
        } while changedAgain
    }
}
