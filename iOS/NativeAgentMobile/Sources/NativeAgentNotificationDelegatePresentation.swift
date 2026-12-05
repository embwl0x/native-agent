import UserNotifications
// Blueprint: | `NativeAgentNotificationDelegatePresentation.swift` | Foreground interruption and response routing policy |

enum NativeAgentNotificationDelegatePresentation {
    static let foregroundPresentationOptions: UNNotificationPresentationOptions = [
        .banner, .list, .sound, .badge,
    ]

    /// Only taps authorize navigation; dismissals and unknown actions must not guess a destination.
    static func shouldRouteUserResponse(actionIdentifier: String) -> Bool {
        actionIdentifier == UNNotificationDefaultActionIdentifier
    }
}
