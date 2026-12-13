import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `ApprovalInboxInjectionApprovalVerifier.swift` | Verify exact injection approval against the inbox |

public enum InjectionApprovalVerification: String, Sendable, Equatable {
    case verified
    case recordNotFound = "approval_record_not_found"
    case notApproved = "approval_not_resolved_approved"
    case toolMismatch = "approval_is_for_a_different_tool"
    case surfaceMismatch = "approval_is_for_a_different_surface"
    case bodyMismatch = "approval_is_for_a_different_body"
    case alreadyConsumed = "approval_already_consumed"
    case malformedRecord = "approval_record_malformed"
    case spendUnavailable = "approval_spend_unrecordable"
}

public struct ApprovalInboxInjectionApprovalVerifier: Sendable {
    private let inbox: ApprovalInbox

    public init(dataRoot: URL) {
        self.inbox = ApprovalInbox(root: dataRoot)
    }

    public init(inbox: ApprovalInbox) {
        self.inbox = inbox
    }

    public func verifyInjectionApproval(
        approvalID: String,
        tool: String,
        surface: String,
        input: [String: JSONValue],
        turn: Turn
    ) async throws -> InjectionApprovalVerification {
        let id = approvalID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return .recordNotFound }
        let record: ApprovalRecord
        do { record = try await inbox.get(id) }
        catch ApprovalInboxError.notFound { return .recordNotFound }

        guard record.status.lowercased() == "resolved",
              record.decision?.lowercased() == "approved" else {
            return .notApproved
        }
        if let executed = record.executedAction, executed != .null {
            return .alreadyConsumed
        }
        guard case .object(let payload) = record.payload else { return .malformedRecord }

        let recordTool = payload["toolName"]?.trimmedString
            ?? payload["tool"]?.trimmedString
            ?? record.action
        guard TextNormalization.trimmedLowercased(recordTool) == TextNormalization.trimmedLowercased(tool) else { return .toolMismatch }

        if let recordSurface = payload["surface"]?.trimmedString,
           TextNormalization.trimmedLowercased(recordSurface) != TextNormalization.trimmedLowercased(surface) {
            return .surfaceMismatch
        }

        guard case .object(let recordInput)? = payload["input"] else { return .malformedRecord }
        guard let approvedDigest = MacInjectionApprovalDigest.digest(tool: tool, input: recordInput, turn: turn),
              let callDigest = MacInjectionApprovalDigest.digest(tool: tool, input: input, turn: turn) else {
            return .malformedRecord
        }
        guard approvedDigest == callDigest else { return .bodyMismatch }

        switch await inbox.consumeInjectionApproval(
            id: id,
            digest: callDigest,
            tool: tool,
            surface: surface
        ) {
        case .spent:
            break
        case .alreadySpent:
            return .alreadyConsumed
        case .unavailable:
            return .spendUnavailable
        }

        return .verified
    }
}
