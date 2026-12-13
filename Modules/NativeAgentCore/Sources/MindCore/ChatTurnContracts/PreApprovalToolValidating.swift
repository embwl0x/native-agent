import NativeAgentCore
import PersistenceCore
// Blueprint: | `PreApprovalToolValidating.swift` | Preapproval argument checks and card reason disclosure |

public protocol PreApprovalToolValidating: Sendable {
    func preApprovalRefusal(
        turn: Turn, invocation: ChatToolInvocation,
        tool: String, input: [String: JSONValue], surface: String
    ) async -> JSONValue?

    func approvalCardReason(
        tool: String, input: [String: JSONValue], surface: String
    ) async -> String?
}
public extension PreApprovalToolValidating {
    func approvalCardReason(
        tool: String, input: [String: JSONValue], surface: String
    ) async -> String? { nil }
}
