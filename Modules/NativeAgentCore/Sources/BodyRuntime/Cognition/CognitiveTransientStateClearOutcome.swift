// Blueprint: | `CognitiveTransientStateClearOutcome.swift` | Report clearing transient cognitive state |

public enum CognitiveTransientStateClearOutcome: Sendable, Equatable {
    case cleared
    case persistenceFailed(String)
    case partiallyCleared(String)
}
