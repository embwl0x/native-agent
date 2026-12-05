import PersistenceCore
// Blueprint: | `SenseOutcome.swift` | Sense read result or failure |

public enum SenseOutcome: Sendable {
    case page(NativePage, SenseProvenance)
    case acted(JSONValue, SenseProvenance)
    case failed(SenseFailure)
}
