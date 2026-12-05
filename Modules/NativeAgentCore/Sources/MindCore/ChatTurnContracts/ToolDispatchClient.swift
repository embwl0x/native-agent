import DeskCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ToolDispatchClient.swift` | Tool dispatch, admitted execution and offered tool catalogs |

public protocol ToolDispatchClient: PreApprovalToolValidating {
    var includeAppOwnedTools: Bool { get }
    func dispatch(tool: String, input: [String: JSONValue], surface: String, turn: Turn, invocation: ChatToolInvocation) async throws -> JSONValue
    func executeAdmitted(_ admission: consuming SecurityToolAdmission, invocation: ChatToolInvocation) async throws -> JSONValue
    func listAvailableTools(turn: Turn?, surface: String) async throws -> [String]
    /// Every dispatcher supplies its actual schema contract, including an explicit empty contract, so the model sees only offered tools.
    func listAvailableToolSchemas(turn: Turn?, surface: String) async throws -> [LLMToolSchema]
    func listAvailableToolSchemas(named names: Set<String>, turn: Turn?, surface: String) async throws -> [LLMToolSchema]
}

extension ToolDispatchClient {
    public var includeAppOwnedTools: Bool { false }

    public func executeAdmitted(_ admission: consuming SecurityToolAdmission, invocation: ChatToolInvocation) async throws -> JSONValue {
        try await dispatch(tool: admission.tool, input: admission.input, surface: admission.surface, turn: admission.turn, invocation: invocation)
    }

    public func listAvailableToolSchemas(named names: Set<String>, turn: Turn?, surface: String) async throws -> [LLMToolSchema] {
        try await listAvailableToolSchemas(turn: turn, surface: surface).filter { names.contains($0.name) }
    }
}
