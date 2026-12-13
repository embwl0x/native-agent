import UserNotifications
// Blueprint: | `NativeAgentNotificationDelegatePresentation.swift` | Foreground interruption and response routing policy |

enum NativeAgentNotificationDelegatePresentation {
    static let foregroundPresentationOptions: UNNotificationPresentationOptions = [
        .banner, .list, .sound, .badge,
    ]

    static func shouldRouteUserResponse(actionIdentifier: String) -> Bool {
        actionIdentifier == UNNotificationDefaultActionIdentifier
    }
}
