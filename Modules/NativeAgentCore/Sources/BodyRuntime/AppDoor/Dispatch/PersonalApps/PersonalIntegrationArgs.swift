import PersistenceCore
// Blueprint: | `PersonalIntegrationArgs.swift` | Common connector argument contract |

protocol PersonalIntegrationArgs: DoorArgs {
    var wire: [String: JSONValue] { get }
}

extension PersonalIntegrationArgs {
    static func run(_ context: ActionContext, _ args: Self) async throws -> JSONValue {
        try await context.client.dispatchMacIntegrationTool(context: context, args: args)
    }
}
