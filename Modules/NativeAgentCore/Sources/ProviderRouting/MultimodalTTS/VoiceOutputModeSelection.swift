import NativeAgentShared
// Blueprint: | `VoiceOutputModeSelection.swift` | Trust policy resolution for voice output |

public enum VoiceOutputModeResolution: Equatable {
    case openAI
    case localConfigured
    case policyUnreadable(reason: String)
}

public enum VoiceOutputModeSelection {
    public static func resolve(for trustPolicy: TrustPolicy) -> VoiceOutputModeResolution {
        (trustPolicy.multimodalPolicy ?? TrustMultimodalPolicy()).tts_openai ? .openAI : .localConfigured
    }

    @MainActor
    public static func resolve(
        policy: TrustPolicy?,
        loadPolicy: @MainActor () async throws -> TrustPolicy,
        failureCause: (Error, String) -> String
    ) async -> VoiceOutputModeResolution {
        if let policy { return resolve(for: policy) }
        do {
            return resolve(for: try await loadPolicy())
        } catch {
            return .policyUnreadable(reason: failureCause(error, "read the voice policy"))
        }
    }
}
