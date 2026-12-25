import NativeAgentShared
import Synchronization
// Blueprint: | `Turn+Undo.swift` | A script can reverse a step before its conversation row lands. The turn holds those receipts until append. |

package final class TurnUndo: TurnPart, Sendable {
    package static let unset: TurnUndo? = nil
    package typealias Pending = (step: UndoStep, ending: UndoEnding?)
    package let pending = Mutex<[String: [Pending]]>([:])
}
