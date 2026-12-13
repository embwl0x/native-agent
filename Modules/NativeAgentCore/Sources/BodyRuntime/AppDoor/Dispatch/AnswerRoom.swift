import Foundation
import NativeAgentCore
// Blueprint: | `AnswerRoom.swift` | Turn answer budget and its turn part |

package final class AnswerRoom: @unchecked Sendable {
    private static let pointer = 1_000
    private let lock = NSLock()
    private var left = ProviderToolResultPage.defaultMaxUTF8Bytes - 2_000
    private var steps: Int
    package init(steps: Int) { self.steps = max(1, steps) }
    package var allowance: (whole: Int, share: Int) {
        lock.withLock {
            let whole = left - Self.pointer * (steps - 1)
            return (whole, whole / steps)
        }
    }
    package func take(_ bytes: Int) { lock.withLock { left -= bytes; steps = max(1, steps - 1) } }
}
package enum AnswerRoomPart: NativeAgentCore.TurnPart { package static let unset: AnswerRoom? = nil }
