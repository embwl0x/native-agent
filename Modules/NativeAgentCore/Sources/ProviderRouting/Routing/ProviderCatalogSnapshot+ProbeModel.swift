import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProviderCatalogSnapshot+ProbeModel.swift` | Choose an available model from a checked probe catalog |

public extension ProviderCatalogSnapshot {
    func probeModel(for id: String) throws -> String {
        guard let provider = providers.first(where: { $0.id == id }) else {
            throw ProviderRoutingError.providerNotFound
        }
        let selectedSurface = MODEL_SURFACES.first { routing.activeProviders[$0] == id }
        let selectedModel = selectedSurface.flatMap { routing.preferences[$0]?.model }
        let offeredModels: [String]
        if case .array(let models)? = provider.modelCatalog {
            offeredModels = models.compactMap {
                guard case .object(let row) = $0, case .string(let model)? = row["id"] else { return nil }
                return model
            }
        } else { offeredModels = [] }
        guard let probeModel = selectedModel.flatMap({ offeredModels.contains($0) ? $0 : nil })
            ?? offeredModels.first else { throw ProviderRoutingError.unavailable }
        return probeModel
    }

}
