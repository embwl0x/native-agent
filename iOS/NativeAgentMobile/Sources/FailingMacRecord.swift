import Foundation
import NativeAgentShared
// Blueprint: | `FailingMacRecord.swift` | Durable Mac record refusal and reason |

struct FailingMacRecord: Codable, Sendable {
    var message: BridgeMessage
    var reason: String
    var firstRefusedAt: Date
}
