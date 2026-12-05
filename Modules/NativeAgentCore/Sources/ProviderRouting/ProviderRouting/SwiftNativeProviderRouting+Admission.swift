import NativeAgentShared
// Blueprint: | `SwiftNativeProviderRouting+Admission.swift` | Checked turn admission through the provider routing owner |

extension SwiftNativeProviderRouting {
    public func checkedRouteAdmission(for surface: String, requestedModel: String? = nil,
        requestedReasoningEffort: String? = nil, suppliedModel: String = "", preview: Bool = false) async throws -> TurnRouteAdmission {
        try await checkedRoutingSnapshot(preview: preview).routeAdmission(for: surface, requestedModel: requestedModel,
            requestedReasoningEffort: requestedReasoningEffort, suppliedModel: suppliedModel)
    }
}
