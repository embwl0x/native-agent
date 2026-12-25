import Foundation
import UserNotifications

// Blueprint: | `DeviceEventIdentity.swift` | Stable cross-device notification/collapse identity and shared authenticated notification category construction, with what a locked screen says in place of the words |

public func nativeAgentNotificationCategories(approvalCategory: String, messageCategory: String,
    approve: String, deny: String, reply: String, replyPlaceholder: String) -> Set<UNNotificationCategory> {
    let authenticated: UNNotificationActionOptions = [.foreground, .authenticationRequired]
    let replyAction = UNTextInputNotificationAction(identifier: reply, title: "Reply", options: .authenticationRequired,
        textInputButtonTitle: "Send", textInputPlaceholder: replyPlaceholder)
    return [
        UNNotificationCategory(identifier: approvalCategory, actions: [
            UNNotificationAction(identifier: approve, title: "Approve", options: authenticated),
            UNNotificationAction(identifier: deny, title: "Decline", options: authenticated.union(.destructive)),
        ], intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: "I have a question for you", options: []),
        UNNotificationCategory(identifier: messageCategory, actions: [replyAction], intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "I wrote to you", options: []),
    ]
}

public enum NativeAgentDeviceEventIdentity {
    private static let canonicalHexCount = 64

    public static func notification(
        userInfo: [String: String],
        fallback: @autoclosure () -> String = UUID().uuidString
    ) -> String {
        if let explicit = userInfo["eventId"].trimmedNonEmpty, isCanonical(explicit) {
            return explicit.lowercased()
        }
        let keys = ["eventId", "dedupKey", "itemId", "approvalId", "taskId", "trigger"]
        for key in keys {
            if let value = userInfo[key].trimmedNonEmpty {
                return SHA256Hex.of(utf8: "notification:\(key):\(value)")
            }
        }
        return SHA256Hex.of(utf8: "notification:fallback:\(fallback())")
    }

    public static func isCanonical(_ value: String) -> Bool {
        value.utf8.count == canonicalHexCount
            && value.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
            }
    }
}
