import NativeAgentShared
import ProviderRouting
// Blueprint: | `NAProviderCatalogProvider+DesktopSnapshot.swift` | Project providers and account readiness for the phone |

extension NAProviderCatalogProvider {
    /// Never expose provider credentials in phone rows.
    public init(_ provider: ProviderInfo) {
        self.init(
            providerID: provider.provider_id,
            displayName: provider.display_name,
            authState: provider.auth_status.state,
            eligible: provider.auth_status.eligible,
            authModes: provider.auth_modes,
            models: provider.models.map { model in
                NAProviderCatalogModel(
                    id: model.id,
                    name: model.name,
                    contextLength: model.context_length,
                    supportsStreaming: model.supports_streaming,
                    supportsVision: model.supports_vision,
                    supportsTools: model.supports_tools,
                    supportsJSONMode: model.supports_json_mode,
                    defaultReasoningEffort: model.default_reasoning_effort,
                    supportedReasoningEfforts: model.supported_reasoning_efforts,
                    supportsFast: model.supports_fast,
                    controlsNote: model.controls_note,
                    offered: model.offered,
                    offerNote: model.offer_note
                )
            }
        )
    }
}
