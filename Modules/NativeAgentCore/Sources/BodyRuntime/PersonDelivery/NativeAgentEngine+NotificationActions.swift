import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `NativeAgentEngine+NotificationActions.swift` | `NativeAgentEngine.handleNotificationAction`; Authenticated native response admission: a banner's Approve or Decline decides only the request it showed, by the fingerprint made with its words (`ShownRequest`), and one without a fingerprint is opened to read |

extension NativeAgentEngine {
    @MainActor
    public func handleNotificationAction(
        _ response: NativeAgentNotificationActions.Response,
        showApprovals: () -> Void,
        resolveApproval: (ShownRequest, String) async -> String?
    ) async throws {
        switch (response.category, response.action) {
        case (NativeAgentNotificationActions.approvalCategory, NativeAgentNotificationActions.approve), (NativeAgentNotificationActions.approvalCategory,
            NativeAgentNotificationActions.deny):
            guard let id = response.approvalID, !id.isEmpty else {
                throw actionError("Approvals are not ready. Open NativeAgent to review the request.")
            }
            showApprovals()
            guard let record = try await self.approvals.list().first(where: { $0.id == id }),
                  record.status == "pending" else {
                throw actionError("This approval is no longer pending.")
            }
            guard let digest = response.route[BridgeMessage.shownRequestKey] else {
                throw actionError("This notification doesn't say exactly what it showed, so nothing was decided. Read the request here, then decide.")
            }
            guard ApprovalChatCards.canResolve(record) else {
                throw actionError(ApprovalChatCards.unavailableText)
            }
            let decision = response.action == NativeAgentNotificationActions.approve ? "approved" : "denied"
            if let failure = await resolveApproval(ShownRequest(id: id, digest: digest), decision) {
                throw actionError(failure)
            }
        default:
            return
        }
    }
}

private func actionError(_ message: String) -> NSError {
    NSError(domain: "NativeAgentNotification", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}
