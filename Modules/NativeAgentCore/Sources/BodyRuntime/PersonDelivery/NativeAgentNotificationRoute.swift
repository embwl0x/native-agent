import Foundation
// Blueprint: | `NativeAgentNotificationRoute.swift` | Define notification route, Desk handle and card keys |

public enum NativeAgentNotificationRoute {
    public static let pageKey = "pageRoute"
    public static let deskHandleKey = "deskHandle"
    public static let cardKey = "cardId"

    public static func deskHandle(in userInfo: [AnyHashable: Any]) -> String? {
        guard let handle = userInfo[deskHandleKey] as? String,
              !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return handle
    }
}
