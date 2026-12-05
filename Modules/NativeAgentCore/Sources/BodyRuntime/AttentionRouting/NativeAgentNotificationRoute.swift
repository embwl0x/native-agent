import Foundation
// Blueprint: | `NativeAgentNotificationRoute.swift` | Define notification route and Desk handle keys |

/// Banner clicks only open the item; they never approve, run or close it.
public enum NativeAgentNotificationRoute {
    public static let pageKey = "pageRoute"
    public static let deskHandleKey = "deskHandle"

    public static func deskHandle(in userInfo: [AnyHashable: Any]) -> String? {
        guard let handle = userInfo[deskHandleKey] as? String,
              !handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return handle
    }
}
