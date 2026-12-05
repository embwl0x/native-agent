import NativeAgentCore
// Blueprint: | `SwiftNativeChatOrchestrationClient+OfferedTools.swift` | Filter offered tool schemas in canonical order |

extension SwiftNativeChatOrchestrationClient {
    /// Both protocols use canonical order so the always-on floor stays stable while remaining schemas retain incoming order.
    static func applyLazyToolFilter(
        to context: TurnContext
    ) -> TurnContext {
        let allowed = SwiftToolDispatcher.alwaysOnCoreNames
        var bySlot: [String: LLMToolSchema] = [:]
        for schema in context.toolSchemas where bySlot[schema.name] == nil && allowed.contains(schema.name) {
            bySlot[schema.name] = schema
        }
        let ordering = SwiftToolDispatcher.canonicalToolOrder(
            context.toolSchemas.map(\.name).filter { bySlot[$0] != nil }
        )
        return context.withToolSchemas(ordering.advertised.compactMap { bySlot[$0] })
    }
}
