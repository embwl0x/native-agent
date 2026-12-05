import Foundation
import UserNotifications
// Blueprint: | `NativeAgentNotificationEventGate.swift` | Event identity and local alert deduplication |

enum NativeAgentNotificationEventGate {
    static func add(
        content: UNNotificationContent,
        eventID: String,
        trigger: UNNotificationTrigger?,
        replyEnvelope: String? = nil,
        center: UNUserNotificationCenter = .current()
    ) async throws -> Bool {
        // Check pending/delivered alerts to avoid duplicates. Keep non-Sendable UserNotifications objects in this task rather than async-let children.
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        let existingRequests = pending + delivered.map(\.request)
        if existingRequests.contains(where: { request in
            NativeAgentRemoteNotificationPayload.matches(request, eventID: eventID)
        }) {
            return false
        }
        let categorized = try MobileNotificationRouting.categorized(content, replyEnvelope: replyEnvelope)
        let alert = try await CommunicationNotification.decorate(categorized)
        try await center.add(UNNotificationRequest(
            identifier: eventID,
            content: alert,
            trigger: trigger
        ))
        return true
    }

    static func eventID(in userInfo: [AnyHashable: Any]) -> String? {
        NativeAgentRemoteNotificationPayload.eventID(in: userInfo)
    }
}
