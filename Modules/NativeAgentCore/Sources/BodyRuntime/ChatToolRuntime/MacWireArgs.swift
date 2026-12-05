import PersistenceCore
// Blueprint: | `MacWireArgs.swift` | Shared dispatch adapters for checked Mac arguments |

protocol MacWireArgs: DoorArgs {
    var wire: [String: JSONValue] { get }
}

extension MacWireArgs {
    static func local(_ context: ActionContext, _ args: Self) async throws -> JSONValue {
        let input = args.wire.merging(context.transportMetadata) { argument, _ in argument }
        return try await context.client.impl_local_connector_tool(turn: context.turn, invocation: context.invocation,
            tool: context.tool, input: input, surface: context.surface)
    }

    static func control(_ context: ActionContext, _ args: Self) async throws -> JSONValue {
        let input = args.wire.merging(context.transportMetadata) { argument, _ in argument }
        return try await context.client.impl_mac_control_tool(turn: context.turn, invocation: context.invocation,
            tool: context.tool, input: input, surface: context.surface)
    }

    static func verbs(_ context: ActionContext, _ args: Self) async throws -> JSONValue {
        let input = args.wire.merging(context.transportMetadata) { argument, _ in argument }
        return try await context.client.impl_mac_four_verbs_tool(turn: context.turn, invocation: context.invocation,
            tool: context.tool, input: input, surface: context.surface)
    }
}
