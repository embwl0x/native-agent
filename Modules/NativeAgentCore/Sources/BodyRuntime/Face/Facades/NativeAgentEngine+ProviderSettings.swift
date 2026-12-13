import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `NativeAgentEngine+ProviderSettings.swift` | Save a provider group's selection or a provider's key and republish routing to sessions, cognition and the phone |

public extension NativeAgentEngine {
    @MainActor
    func saveProviderGroupSelection(
        group: ProviderSurfaceGroup, providerID: String? = nil, model: String? = nil,
        reasoningEffort: String? = nil, serviceTier: String? = nil, clearOverride: Bool = false, explicitControls: Bool = false
    ) async throws -> ProviderGroupWriteResult {
        let result = try await providers.routing.saveGroupSelection(
            group: group, providerID: providerID, model: model, reasoningEffort: reasoningEffort,
            serviceTier: serviceTier, clearOverride: clearOverride, explicitControls: explicitControls
        )
        await providers.publishCommittedRouting(result.snapshot)
        _ = await providers.refreshSettings(refreshCatalog: false) { error, _ in error.localizedDescription }
        await providers.refreshSessionsAfterRoutingWrite()
        if group.surfaces.contains("cognition_reflection") {
            await Self.liveCognition?.refreshConfiguration()
        }
        Task { _ = await Self.liveDeviceSync.bridge.publishProviderCatalogStatus() }
        return result
    }

    @MainActor
    func configureProvider(_ id: String, apiKey: String?, authMode: String, defaultModel: String?) async throws {
        try await providers.configureProvider(id: id, apiKey: apiKey, authMode: authMode, defaultModel: defaultModel)
        Task { _ = await Self.liveDeviceSync.bridge.publishProviderCatalogStatus() }
    }

}
