import Foundation
import NativeAgentShared
import ProviderRouting
// Blueprint: | `CodexAccountModelCatalog.swift` | `CodexAccountModelCatalog.modelCatalogItems`: the Codex models a person can select |

extension CodexAccountModelCatalog {
    func modelCatalogItems() -> [ModelCatalogItem] {
        models(providerID: "codex").map {
            ModelCatalogItem(
                id: $0.id,
                displayName: $0.displayName,
                description: $0.description,
                defaultReasoningEffort: $0.defaultReasoningEffort,
                supportedReasoningEfforts: $0.supportedReasoningEfforts,
                supportsFast: $0.supportsFast,
                priority: $0.priority
            )
        }
    }


}
