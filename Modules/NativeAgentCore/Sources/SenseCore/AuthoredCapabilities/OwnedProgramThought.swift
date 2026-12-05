import PersistenceCore
// Blueprint: | `OwnedProgramThought.swift` | Authored program thought output and retained notebook effects |

public struct OwnedProgramThought: Sendable {
    public let output: Result<String, any Error>
    public let effects: String
    public init(output: Result<String, any Error>, effects: String) {
        self.output = output; self.effects = effects
    }
}
