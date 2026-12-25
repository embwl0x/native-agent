import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `ConnectorActionPlatform.swift` | `ConnectorActionPlatform` protocol; `spotlight`, `postMessage` |

public protocol ConnectorActionPlatform: Sendable {
    func spotlight(input: [String: JSONValue], turn: Turn) async throws -> MacControlResult
    func postMessage(_ note: NotificationDefaults.Note, turn: Turn) async throws -> [String: JSONValue]
}
