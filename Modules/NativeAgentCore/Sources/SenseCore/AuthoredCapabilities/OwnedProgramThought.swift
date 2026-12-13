import NativeAgentCore
// Blueprint: | `OwnedProgramThought.swift` | Authored program thought output and retained notebook effects |

public struct OwnedProgramThought: Sendable {
    public let output: Result<String, any Error>
    public let effects: ToolFailureError.Effects
    public init(output: Result<String, any Error>, effects: ToolFailureError.Effects) {
        self.output = output; self.effects = effects
    }
}
