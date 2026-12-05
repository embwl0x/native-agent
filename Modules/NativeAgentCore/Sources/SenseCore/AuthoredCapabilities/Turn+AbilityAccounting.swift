import NativeAgentCore
// Blueprint: | `Turn+AbilityAccounting.swift` | Turn-held ability run source used by accounting |

private enum AbilityRunSourcePart: TurnPart {
    static let unset: AbilityStore.RunSource? = nil
}

extension Turn {
    public var abilityRunSource: AbilityStore.RunSource? {
        get { self[AbilityRunSourcePart.self] }
        set { self[AbilityRunSourcePart.self] = newValue }
    }
}
