import NativeAgentShared
// Blueprint: | `CognitiveSubstrate+Session.swift` | Session identity normalization for cognitive records |

extension CognitiveSubstrate {
    nonisolated static func cleanedSessionId(_ value: String?) -> String? {
        value.trimmedNonEmpty
    }
}
