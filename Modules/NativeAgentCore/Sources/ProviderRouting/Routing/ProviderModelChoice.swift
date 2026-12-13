import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProviderModelChoice.swift` | Model and effort checks. Tiers use `ProviderRouter.requireAdmittedRoute` |

public enum ProviderModelChoice {
    public static func rejection(
        provider: String?,
        model: String?,
        reasoningEffort: String?,
        accountModels: [CodexAccountModelCatalog.Model]? = nil,
        moonshotModels: [ProviderModelInfo]? = nil,
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> String? {
        let route = provider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let id = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !route.isEmpty else { return "Choose the account this runs on." }
        guard !id.isEmpty else { return "Choose a model on that account." }
        guard !effort.isEmpty else { return "Choose a Think level for that model." }
        guard REASONING_EFFORT_OPTIONS.contains(effort) else {
            return "\(effort) is not a Think level."
        }
        let moonshot = ProviderFamilyIdentity.normalize(route) == "moonshot" ? moonshotModels : nil
        guard moonshot.map({ $0.contains { $0.id.lowercased() == id.lowercased() } })
            ?? accountModels.map({ $0.contains { $0.id.lowercased() == id.lowercased() } })
            ?? FirstPartyModelCatalog.routeCarries(id, providerID: route, dataRoot: dataRoot) else {
            return "\(route) does not serve \(id). Pick a model that account offers."
        }
        guard let supported = moonshot.flatMap({ _ in MoonshotModelCatalog.supportedReasoningEfforts(for: id) })
            ?? accountModels?.first(where: { $0.id.lowercased() == id.lowercased() })?.supportedReasoningEfforts
            ?? FirstPartyModelCatalog.routeSupportedEfforts(id, providerID: route, dataRoot: dataRoot), !supported.isEmpty else {
            return "Think controls for \(id) on \(route) are unknown. Refresh its model catalog in Providers."
        }
        if !supported.contains(effort) {
            return "\(id) does not support Think \(effort); it supports "
                + supported.joined(separator: ", ") + "."
        }
        return nil
    }
}
