import DeskCore
import MindCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatchClient+Invocation.swift` | Dispatch with an explicit invocation |

public extension ToolDispatchClient {
    func withToolArguments(
        turn: Turn, invocation: ChatToolInvocation, tool: String, input: [String: JSONValue], surface: String,
        body: ([String: JSONValue], ChatToolInvocation) async throws -> JSONValue
    ) async throws -> JSONValue {
        let canonical = CanonicalToolNameDispatcher.canonical(tool)
        if let current = invocation.admittedArguments, current.tool == canonical, current.input == input { return try await body(input, invocation) }
        // Registered native contracts exist independently of whether Trust currently offers their actions. Admission must still reach the action's
        // permission/remedy owner, rather than treat a hidden action as a missing schema. Authored contracts come from their live catalog.
        let schema: LLMToolSchema?
        if let declared = AppActionBinding.declaredSchema(canonical) { schema = declared }
        else { schema = try await listAvailableToolSchemas(named: [canonical], turn: turn, surface: surface).first { $0.name == canonical } }
        let normalized = try ToolArguments.admitted(input, tool: canonical, schema: schema, wake: invocation.wake)
        return try await body(normalized, invocation.with(\.admittedArguments, (canonical, normalized)))
    }
}
