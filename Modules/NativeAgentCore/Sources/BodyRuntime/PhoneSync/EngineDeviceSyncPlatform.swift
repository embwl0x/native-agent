import Foundation
import NativeAgentCore
import MacNerves
import PersistenceCore
// Blueprint: | `EngineDeviceSyncPlatform.swift` | Platform-supplied Mac effects for phone requests |

public protocol EngineDeviceSyncPlatform: Sendable {
    @MainActor func runMacControl(path: String, bodyData: Data, turn: Turn, context: MacOperationContext) async throws -> JSONValue
}
