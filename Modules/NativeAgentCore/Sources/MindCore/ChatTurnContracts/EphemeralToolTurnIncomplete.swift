// Blueprint: | `EphemeralToolTurnIncomplete.swift` | Incomplete ephemeral turn outcome with its retained reply |

public struct EphemeralToolTurnIncomplete: Error, Sendable {
    public let output: String
    public let reason: String

    public init(output: String, reason: String) {
        self.output = output
        self.reason = reason
    }
}
