import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import MacNerves
import DeskCore
import ProviderRouting
// Blueprint: | `ApprovalExecution+Replay.swift` | Exact chat tool approval replay interpretation |
extension ApprovalExecution {
    struct ChatToolApprovalReplay: Sendable {
        let toolName: String
        let surface: String
        let fileAccess: String
        let fileAccessCeiling: Result<ICloudChatFileAccessPolicy.Ceiling, any Error>
        let input: [String: JSONValue]
        let sessionId: String?
        let envelope: TurnEnvelope
    }
    static func chatToolApprovalReplay(from rec: ApprovalRecord) -> ChatToolApprovalReplay? {
        guard case .object(let payload) = rec.payload,
              payload["kind"] == .string("chat_tool_approval"),
              case .object(let origin)? = payload["origin"],
              let toolName = payload["toolName"]?.trimmedString,
              let surface = payload["surface"]?.trimmedString,
              case .object(let input)? = payload["input"],
              let envelope = TurnEnvelope.fromPersistedApprovalOrigin(origin, surface: surface) else { return nil }
        let sessionId = origin["sessionId"]?.trimmedString
        let fileAccess = if case .string(let mode)? = payload["fileAccess"] { mode } else { "auto" }
        let ceiling = Result {
            guard let saved = payload["fileAccessCeiling"] else {
                throw ToolFailureError("This approval has no recorded file-access ceiling; raise a new request from its originating conversation.",
                    effects: .none, code: "approval_file_access_unavailable")
            }
            return try JSONDecoder().decode(ICloudChatFileAccessPolicy.Ceiling.self, from: saved.serializedData(pretty: false))
        }
        let signedDecision: Bool? = if case .signedIOS? = rec.resolutionProvenance?.transport { true } else { nil }
        let unprovenLocalPerson: Bool?? = envelope.agent == nil && envelope.declaredRemote == false ? .some(nil) : nil
        return ChatToolApprovalReplay(
            toolName: toolName,
            surface: surface,
            fileAccess: fileAccess,
            fileAccessCeiling: ceiling,
            input: input,
            sessionId: sessionId,
            envelope: envelope.replacing(commandSignatureVerified: .some(signedDecision), declaredRemote: unprovenLocalPerson)
        )
    }
    @discardableResult
    public func reconcileUnappliedChatToolApprovalExecutions(
        dataRoot: URL,
        records: [ApprovalRecord]
    ) async -> (executed: Int, failures: Set<String>) {
        var failures: Set<String> = []
        var executed = 0
        for rec in records where rec.replacedBy == nil && !rec.takenBack {
            guard let replay = Self.chatToolApprovalReplay(from: rec) else { continue }
            if rec.executedAction == nil {
                nativeLog("[approvalReconcile] reconciling eligible resolved chat tool approval "
                    + "\(rec.id) action=\(rec.action) decision=\(rec.decision ?? "?")")
                await applyResolvedChatToolApproval(from: rec, replay: replay, dataRoot: dataRoot)
                executed += 1
            }
            if !(await ensureChatToolApprovalOutcomeReceipt(
                approvalID: rec.id, dataRoot: dataRoot)) {
                failures.insert(rec.id)
            }
        }
        return (executed, failures)
    }
}
