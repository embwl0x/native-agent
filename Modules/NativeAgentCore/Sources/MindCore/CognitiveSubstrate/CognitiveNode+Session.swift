import PersistenceCore
// Blueprint: | `CognitiveNode+Session.swift` | Cognitive node session identity from its metadata |

extension CognitiveNode {
    var sessionId: String? {
        CognitiveSubstrate.cleanedSessionId(metadata.sessionIdString)
    }
}
