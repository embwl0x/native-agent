import Foundation
import NativeAgentShared
// Blueprint: | `ProviderModelChoice.swift` | Model and effort checks. Tiers use `ProviderRouter.requireAdmittedRoute` |

enum ProviderModelChoice {
    static func rejection(catalog: ProviderRouter.Catalog, model: String?, reasoningEffort: String?) -> String? {
        let route = catalog.route
        let id = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard !route.isEmpty else { return "Choose the account this runs on." }
        guard !id.isEmpty else { return "Choose a model on that account." }
        guard !effort.isEmpty else { return "Choose a Think level for that model." }
        guard REASONING_EFFORT_OPTIONS.contains(effort) else {
            return "\(effort) is not a Think level."
        }
        let row = catalog.row(id)
        if row == nil, catalog.canRetirePick {
            return "\(route) does not serve \(id). Pick a model that account offers."
        }
        guard let supported = row?.supported_reasoning_efforts, !supported.isEmpty else {
            return "Think controls for \(id) on \(route) are unknown. Refresh its model catalog in Providers."
        }
        if !supported.contains(effort) {
            return "\(id) does not support Think \(effort); it supports "
                + supported.joined(separator: ", ") + "."
        }
        return nil
    }
}
