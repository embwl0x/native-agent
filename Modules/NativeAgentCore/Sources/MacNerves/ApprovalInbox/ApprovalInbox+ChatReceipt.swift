import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ApprovalInbox+ChatReceipt.swift` | Approval receipt rows and healing order; transcript bytes are written through ContactThread |

extension ApprovalInbox {
    public func writeChatReceipt(
        approvalID: String, sessionID: String, toolName: String, surface: String,
        summary: String, resultClass: String, resultStatus: String?, ok: Bool?, resultPreview: String?,
        returnedID: String? = nil, effects: String? = nil,
        undoSteps: JSONValue? = nil, recoveredAt: String? = nil
    ) async throws {
        guard !sessionID.isEmpty, sessionID != ".", sessionID != "..",
              !sessionID.contains("/"), !sessionID.contains("\\") else {
            throw ApprovalInboxError.malformedResponse("invalid receipt session")
        }
        let path = root.appendingPathComponent("chat/messages")
            .appendingPathComponent("\(sessionID).jsonl")
        try await ContactThread.upsertApprovalReceipt(at: path, approvalID: approvalID, recoveredAt: recoveredAt) { priorObject in
            let now = NativeTimestampFormat.plainZulu(Date())
            let inputJSON = try JSONValue.object([
                "approvalId": .string(approvalID),
            ]).serialize(pretty: false)
            var metadata: [String: JSONValue] = [
                "kind": .string("tool_use"),
                "toolName": .string(toolName),
                "inputJSON": .string(inputJSON),
                "resultSummary": .string(summary),
                "approvalId": .string(approvalID),
                "postApproval": .bool(true),
            ]
            metadata["undoSteps"] = undoSteps ?? priorObject?["metadata"]?.objectValue?["undoSteps"]
            metadata[UndoEnding.key] = priorObject?["metadata"]?.objectValue?[UndoEnding.key]
            if let ok { metadata["ok"] = .bool(ok) }
            metadata["resultClass"] = .string(resultClass)
            if let resultStatus { metadata["resultStatus"] = .string(resultStatus) }
            if let returnedID { metadata["resultReturnedID"] = .string(returnedID) }
            if let effects { metadata["resultEffects"] = .string(effects) }
            if let resultPreview, !resultPreview.isEmpty {
                metadata["resultBody"] = .string(resultPreview)
            }
            return .object([
                "id": priorObject?["id"] ?? .string(UUID().uuidString.lowercased()),
                "sessionId": .string(sessionID),
                "role": .string("tool"),
                "content": .string(""),
                "createdAt": priorObject?["createdAt"] ?? .string(recoveredAt ?? now),
                "source": .string(ChatThreadKind.transcriptSource(surface: surface)),
                "runId": .string("approval-\(approvalID)"),
                "metadata": .object(metadata),
            ])
        }
    }
}
