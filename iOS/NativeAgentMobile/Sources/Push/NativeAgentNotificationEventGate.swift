import Foundation
// Blueprint: | `NativeAgentNotificationEventGate.swift` | Event identity of a received alert |

enum NativeAgentNotificationEventGate {
    static func eventID(in userInfo: [AnyHashable: Any]) -> String? {
        NativeAgentRemoteNotificationPayload.eventID(in: userInfo)
    }
}
