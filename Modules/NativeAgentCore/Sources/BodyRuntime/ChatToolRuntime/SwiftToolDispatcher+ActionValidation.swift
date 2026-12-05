import MacNerves
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftToolDispatcher+ActionValidation.swift` | Write-free action validation |

extension SwiftToolDispatcher {
    func argumentRefusal(tool: String, input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async -> JSONValue? {
        let tool = CanonicalToolNameDispatcher.canonical(tool)
        if tool == "desk_close" {
            do { try Self.validateDeskClose(input) }
            catch { return ChatToolOutcome.failure(error: error, tool: tool) }
        }
        if let appTools, executorOwnedToolNames.contains(tool) {
            return await appTools.argumentRefusal(tool: tool, input: input, turn: turn, execution: execution)
        }
        if tool == "apply_patch" { return Self.builderValidatePatch(input["patch"]?.stringValue).refusal }
        return await macIntegrationBridge?.argumentRefusal(tool: tool, input: input, turn: turn)
    }
}
