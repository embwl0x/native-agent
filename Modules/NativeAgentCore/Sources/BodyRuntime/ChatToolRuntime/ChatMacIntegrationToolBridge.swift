import MindCore
import MacNerves
import NativeAgentCore
// Blueprint: | `ChatMacIntegrationToolBridge.swift` | Bind Mac integrations to the originating turn |

public protocol ChatMacIntegrationToolBridge: MacIntegrationToolBridge, PureToolArgumentValidating {
    func serving(turn: Turn, context: MacOperationContext) -> any MacIntegrationToolBridge
}
