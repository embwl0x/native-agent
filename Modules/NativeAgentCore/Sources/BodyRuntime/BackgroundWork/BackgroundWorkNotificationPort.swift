import Foundation
import NativeAgentCore
import SenseCore
// Blueprint: | `BackgroundWorkNotificationPort.swift` | Attention notification dependency for background work |

public protocol BackgroundWorkNotificationPort: Sendable {
    @discardableResult
    func tell(_ matter: Matter, dataRoot: URL, reach: AttentionRouter.Reach, turn: Turn?) async throws -> AttentionOutcome
}
