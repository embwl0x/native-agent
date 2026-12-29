import NativeAgentCore
import PersistenceCore
// Blueprint: | `PreApprovalToolValidating.swift` | Check arguments before approval |

public protocol PreApprovalToolValidating: Sendable {
    func preApprovalRefusal(
        turn: Turn, invocation: ChatToolInvocation,
        tool: String, input: [String: JSONValue], surface: String
    ) async -> JSONValue?
}
