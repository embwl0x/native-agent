import Foundation
import UserNotifications
import NativeAgentShared
// Blueprint: | `NativeAgentBridgeNotificationScheduler.swift` | Signed bridge alert admission and local scheduling |

enum NativeAgentBridgeNotificationScheduler {
    static func schedule(_ msg: BridgeMessage) async -> Bool {
        let metadata = msg.metadata ?? [:]
        guard let title = metadata["title"].trimmedNonEmpty, let body = metadata["body"].trimmedNonEmpty else {
            await reportFailure("The Mac's notification has no title or body. Refresh Activity on the Mac to repair its notification publication.")
            return false
        }
        var userInfo: [String: Any] = [:]
        for (key, value) in metadata where key.hasPrefix("userInfo.") {
            let cleanKey = String(key.dropFirst("userInfo.".count))
            guard !cleanKey.isEmpty else { continue }
            userInfo[cleanKey] = value
        }
        if userInfo["screen"] == nil {
            userInfo["screen"] = "activity"
        }
        guard let eventID = userInfo["eventId"] as? String,
              NativeAgentDeviceEventIdentity.isCanonical(eventID) else {
            await reportFailure("The Mac's notification has no canonical event identity. Refresh Activity on the Mac to repair its notification publication.")
            return false
        }
        userInfo["messageId"] = msg.id
        userInfo["source"] = userInfo["source"] ?? "mac_icloud_bridge"

        // CloudKit renders ordinary alerts; signed receipt acknowledgment must not post a duplicate local notification.
        if userInfo["source"] as? String != "requested_result" {
            await iCloudSyncEngine.shared.sendNotificationReceipt(eventID: eventID, channel: "icloud_bridge_record")
            return true
        }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            do {
                guard try await center.requestAuthorization(options: [.alert, .badge, .sound]) else {
                    await reportFailure(
                        "iPhone notifications are not allowed. Enable notifications for NativeAgent in iPhone Settings to receive this retained alert.")
                    return false
                }
            } catch {
                await reportFailure(
                    "iPhone notification permission could not be requested: \(error.localizedDescription). Check Notifications in iPhone Settings.")
                return false
            }
        } else if settings.authorizationStatus == .denied {
            await reportFailure("iPhone notifications are disabled. Enable notifications for NativeAgent in iPhone Settings to receive this retained alert.")
            return false
        }

        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle = metadata["subtitle"].trimmedNonEmpty { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        if (metadata["urgency"] ?? (userInfo["urgency"] as? String))?.lowercased() == "urgent" {
            content.interruptionLevel = .timeSensitive
        }

        do {
            let replyEnvelope = try MobileNotificationRouting.replySession(metadata).map { _ in
                try NAChatMessageCodec.encode(msg).payloadJSON
            }
            let added = try await NativeAgentNotificationEventGate.add(
                content: content,
                eventID: eventID,
                trigger: nil,
                replyEnvelope: replyEnvelope,
                center: center
            )
            NSLog("[NativeAgentMobile] bridge notification %@ event=%@ msg=%@",
                  added ? "scheduled" : "deduplicated", eventID, msg.id)
            await iCloudSyncEngine.shared.sendNotificationReceipt(
                eventID: eventID,
                channel: "icloud_bridge"
            )
            return true
        } catch {
            NSLog("[NativeAgentMobile] bridge notification failed id=%@: %@", msg.id, error.localizedDescription)
            await reportFailure(
                "The iPhone could not prepare this notification: \(error.localizedDescription). Check Notifications in iPhone Settings, then refresh Activity.")
            return false
        }
    }

    private static func reportFailure(_ message: String) async {
        await MainActor.run { iCloudSyncEngine.shared.syncError = message }
    }
}
