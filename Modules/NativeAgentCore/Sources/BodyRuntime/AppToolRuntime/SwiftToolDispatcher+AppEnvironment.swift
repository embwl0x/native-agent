import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SwiftToolDispatcher+AppEnvironment.swift` | Dispatcher binding to app-owned effects |

extension SwiftToolDispatcher {
    public func withAuthoredProgramHost<Value: Sendable>(surface: String, turn: Turn, execution: AppActionExecution,
        operation: @Sendable (Turn, AppActionExecution) async throws -> Value) async throws -> Value {
        guard let appEnvironment else { throw ToolFailureError("The originating app door is unavailable.", effects: .none) }
        return try await appEnvironment.withAuthoredProgramHost(client: self, surface: surface, turn: turn, execution: execution, operation: operation)
    }

    public func toolManifest(detail: String?, surface: String = "chat", turn: Turn) async throws -> JSONValue {
        let catalog = try await toolManifest(turn: turn, detail: detail, surface: surface)
        guard let appEnvironment else { return catalog }
        return await appEnvironment.withTrust(catalog: catalog, surface: surface, turn: turn)
    }
}
