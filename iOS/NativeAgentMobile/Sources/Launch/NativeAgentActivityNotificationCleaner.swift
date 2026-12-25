import Foundation
import NativeAgentShared
import UserNotifications
// Blueprint: | `NativeAgentActivityNotificationCleaner.swift` | Which delivered alerts are settled and can leave Notification Center |

enum NativeAgentActivityNotificationCleaner {
    static func notificationIDsToRemove(
        inboxItems: [InboxItemRecord],
        approvals: [ApprovalRequest],
        deliveredNotifications: [UNNotification]
    ) -> [String] {
        let resolvedItems = Set(inboxItems.filter { ["read", "archived", "dismissed"].contains($0.status) }.map(\.id))
        let resolvedApprovals = Set(approvals.filter { [.approved, .denied, .expired].contains($0.outcome) }.map(\.id))
        return deliveredNotifications.compactMap { notification in
            let payload = notification.request.content.userInfo
            let info = payload["nativeagent"] as? [AnyHashable: Any] ?? payload
            if let approval = infoString("approvalId", in: info), !approval.isEmpty {
                return resolvedApprovals.contains(approval) ? notification.request.identifier : nil
            }
            guard let item = infoString("itemId", in: info), !item.isEmpty, resolvedItems.contains(item),
                  infoString("sessionId", in: info)?.isEmpty != false else { return nil }
            return notification.request.identifier
        }
    }

    private static func infoString(_ key: String, in info: [AnyHashable: Any]) -> String? {
        if let value = info[AnyHashable(key)] {
            return String(describing: value)
        }
        return nil
    }
}
