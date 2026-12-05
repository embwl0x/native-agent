import PersistenceCore
// Blueprint: | `CognitiveEvent+Session.swift` | Cognitive event session identity from its metadata |

extension CognitiveEvent {
    var sessionId: String? {
        CognitiveSubstrate.cleanedSessionId(metadata.sessionIdString)
    }
}
