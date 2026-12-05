import Foundation
import NativeAgentCore
import MindCore
import DeskCore
import PersistenceCore
import MacNerves
// Blueprint: | `ApprovalTransactionEffects.swift` | Host effect port for approval execution and approved replay. |

public protocol ApprovalTransactionEffects: Sendable {
    /// Only a reviewed digest admits executable code as the user's; nil restores Markdown guidance.
    func enableSkill(name: String, reviewedDigest: String?, turn: Turn) async throws
    func runConnectorAction(descriptor: ConnectorActionDescriptor, dryRun: Bool, input: [String: JSONValue], approvedReplayApprovalID: String,
        dataRoot: URL, turn: Turn) async throws -> ConnectorActionReceipt
    func toolDispatchClient(enforceAppAutonomy: Bool) -> any ToolDispatchClient
    func continueChatToolApproval(dataRoot: URL, sessionID: String, turn: Turn, prompt: String, fileAccess: String) async throws
    func chatTurnCompleted(sessionID: String?) async
    func observeBrowserMotorAction(runID: String, dataRoot: URL) async
    func executeApprovedBrowserRun(from record: ApprovalRecord) async throws -> JSONValue
    func finishRejectedBrowserRun(from record: ApprovalRecord, status: String) async throws -> JSONValue
}
