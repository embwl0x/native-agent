import NativeAgentShared
// Blueprint: | `QuietProviderAccount+Settings.swift` | Provider account fields for Settings |

extension QuietProviderAccount {
    public init(providerID: String, authState: String, eligible: Bool, models: [ProviderModelInfo], refusal: String? = nil) {
        self.init(id: providerID, authState: authState, eligible: eligible, models: models.map {
            QuietProviderModel(
                id: $0.id,
                defaultEffort: $0.default_reasoning_effort ?? "",
                efforts: $0.supported_reasoning_efforts ?? [],
                supportsFast: $0.supports_fast == true,
                reasoningCapabilitiesKnown: $0.supported_reasoning_efforts != nil,
                offered: $0.isOffered, refusal: refusal)
        })
    }
}
