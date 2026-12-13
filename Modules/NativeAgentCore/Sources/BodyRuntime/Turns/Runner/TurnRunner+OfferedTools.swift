import NativeAgentCore
// Blueprint: | `TurnRunner+OfferedTools.swift` | Filter offered tool schemas in canonical order |

extension TurnRunner {
    static func applyLazyToolFilter(
        to context: TurnContext
    ) -> TurnContext {
        let allowed = ToolDispatcher.alwaysOnCoreNames
        var bySlot: [String: LLMToolSchema] = [:]
        for schema in context.toolSchemas where bySlot[schema.name] == nil && allowed.contains(schema.name) {
            bySlot[schema.name] = schema
        }
        let ordering = ToolDispatcher.canonicalToolOrder(
            context.toolSchemas.map(\.name).filter { bySlot[$0] != nil }
        )
        return context.withToolSchemas(ordering.advertised.compactMap { bySlot[$0] })
    }
}
