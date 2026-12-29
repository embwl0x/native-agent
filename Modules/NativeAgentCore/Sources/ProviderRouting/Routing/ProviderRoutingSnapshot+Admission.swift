import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `ProviderRoutingSnapshot+Admission.swift` | Admit a turn against one provider routing snapshot |

extension ProviderRoutingSnapshot {
    public func provider(for surface: String) -> String? {
        ProviderRoutingSurfaceLookup.value(activeProviders, surface) ?? activeProviders["chat"]
    }

    package func memoryJudgmentAdmission() throws -> TurnRouteAdmission {
        try routeAdmission(for: "memory", inheritChat: false)
    }

    public func routeAdmission(for surface: String, requestedModel: String? = nil,
        requestedReasoningEffort: String? = nil, suppliedModel: String = "",
        choice: ProviderTurnChoice? = nil,
        call: LLMCall? = nil, inheritChat: Bool = true) throws -> TurnRouteAdmission {
        if let held = TurnRouteAdmission(heldBy: call, for: surface) { return held }
        let routingSurface = canonicalRoutingSurface(surface)
        let choice = choice ?? call?.turn?.providerChoice
        if let choice {
            guard !choice.provider.isEmpty, !choice.model.isEmpty, !choice.reasoningEffort.isEmpty else {
                throw ProviderFailure.Diagnostic(cause: .modelUnavailable, detail: "Choose a provider, model and Think level.")
            }
            return TurnRouteAdmission(routingSurface: routingSurface, modelId: choice.model,
                reasoningEffort: choice.reasoningEffort, providerId: choice.provider,
                serviceTier: choice.fast ? "priority" : "default")
        }
        if let fault = unusablePickNotice(for: routingSurface) {
            if catalogIssues[routingSurface] == .unverified { throw ProviderFailure.unverifiedCatalog(fault) }
            throw ProviderFailure.Diagnostic(cause: .modelUnavailable, detail: fault)
        }
        let preference = ProviderRoutingSurfaceLookup.value(self.preferences, routingSurface)
            ?? (inheritChat ? self.preferences["chat"] : nil)
        let configuredModel = preference?.model
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let supplied = suppliedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested = requestedModel?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let admittedModel: String
        if !supplied.isEmpty {
            admittedModel = supplied
        } else if ProviderRoutingSurfaceLookup.value(self.activeProviders, routingSurface) != nil {
            admittedModel = configuredModel
        } else {
            admittedModel = requested.isEmpty ? configuredModel : requested
        }
        guard !admittedModel.isEmpty else {
            guard let notice = ProviderSurfaceGroups.members(of: routingSurface)
                .compactMap({ self.unusablePickNotice(for: $0) }).first ?? self.unusablePickNotice(for: "chat") else {
                throw LLMError.failure(.noModel)
            }
            throw ProviderFailure.Diagnostic(cause: .modelUnavailable, detail: "\(notice) Open Providers to pick one.")
        }
        let requestedEffort = requestedReasoningEffort?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return TurnRouteAdmission(
            routingSurface: routingSurface,
            modelId: admittedModel,
            reasoningEffort: requestedEffort.isEmpty
                ? (preference?.reasoningEffort ?? DEFAULT_REASONING_EFFORT) : requestedEffort,
            providerId: inheritChat ? provider(for: routingSurface)
                : ProviderRoutingSurfaceLookup.value(self.activeProviders, routingSurface),
            serviceTier: preference?.serviceTier ?? "default"
        )
    }
}
