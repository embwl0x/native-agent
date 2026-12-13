import NativeAgentCore
import NativeAgentShared
// Blueprint: | `TurnRouteAdmission.swift` | Admitted model, account, effort and tier for one turn |

public struct TurnRouteAdmission: Sendable, Equatable {
    public let routingSurface: String
    public let modelId: String
    public let reasoningEffort: String?
    public let providerId: String?
    public let serviceTier: String?
    public init(routingSurface: String, modelId: String, reasoningEffort: String?,
                providerId: String?, serviceTier: String?) {
        self.routingSurface = routingSurface; self.modelId = modelId
        self.reasoningEffort = reasoningEffort; self.providerId = providerId; self.serviceTier = serviceTier
    }

    init?(heldBy call: LLMCall?, for surface: String) {
        guard let held = call?.admission else { return nil }
        self.init(routingSurface: canonicalRoutingSurface(surface), modelId: held.model,
            reasoningEffort: held.reasoningEffort, providerId: held.provider, serviceTier: held.serviceTier)
    }

    public var modelAdmission: ModelAdmission {
        get throws { try checkedModelAdmission(serviceTierOverride: nil) }
    }

    public func checkedModelAdmission(serviceTierOverride: String?) throws -> ModelAdmission {
        guard let providerId, !providerId.isEmpty else { throw LLMError.notConfigured(provider: "router") }
        return ModelAdmission(provider: providerId, model: modelId,
            reasoningEffort: reasoningEffort, serviceTier: serviceTierOverride ?? serviceTier)
    }
}
