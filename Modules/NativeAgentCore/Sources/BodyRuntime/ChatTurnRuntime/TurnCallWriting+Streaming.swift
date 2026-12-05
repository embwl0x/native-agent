import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `TurnCallWriting+Streaming.swift` | Project a streaming tool call into its displayed name and input |

public extension TurnCallWriting {
    /// A streaming call shows the name its dispatch will show: an `app` call by its action once the input names it.
    init(streaming input: LLMStreamCallInput) {
        if let action = ChatTurnFailure.clippedActionID(input.head) {
            self.init(call: ToolNameAliases.shown(input.name, input: .object(["action": .string(action)])).name, bytes: input.bytes)
        } else {
            self.init(call: input.name, bytes: input.bytes)
        }
    }
}
