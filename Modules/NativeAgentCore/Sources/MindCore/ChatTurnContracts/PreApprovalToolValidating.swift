import NativeAgentCore
import PersistenceCore
// Blueprint: | `PreApprovalToolValidating.swift` | Preapproval argument checks and card reason disclosure |

/// One dispatch shape for catalogs, gates and profiles. The caller supplies
/// its operation explicitly; no smaller overload can discard it in a wrapper.
public protocol PreApprovalToolValidating: Sendable {
    func preApprovalRefusal(
        turn: Turn, invocation: ChatToolInvocation,
        tool: String, input: [String: JSONValue], surface: String
    ) async -> JSONValue?

    /// Only the implementation knows the exact setup file, entry and access; disclose these before approval. Nil preserves the caller’s reason.
    func approvalCardReason(
        tool: String, input: [String: JSONValue], surface: String
    ) async -> String?
}
public extension PreApprovalToolValidating {
    func approvalCardReason(
        tool: String, input: [String: JSONValue], surface: String
    ) async -> String? { nil }
}
