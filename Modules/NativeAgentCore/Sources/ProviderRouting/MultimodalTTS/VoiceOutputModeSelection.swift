import NativeAgentShared
// Blueprint: | `VoiceOutputModeSelection.swift` | The read-aloud route Trust allows |

public enum VoiceOutputModeResolution: Equatable {
    case openAI
    case localConfigured
}

public enum VoiceOutputModeSelection {
    public static func resolve(for trustPolicy: TrustPolicy) -> VoiceOutputModeResolution {
        (trustPolicy.multimodalPolicy ?? TrustMultimodalPolicy()).tts_openai ? .openAI : .localConfigured
    }
}
