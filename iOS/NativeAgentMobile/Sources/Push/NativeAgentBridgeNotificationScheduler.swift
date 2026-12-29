import Foundation
import NativeAgentShared
// Blueprint: | `NativeAgentBridgeNotificationScheduler.swift` | Signed bridge alert admission and receipt; CloudKit renders every alert |

enum NativeAgentBridgeNotificationScheduler {
    static func schedule(_ msg: BridgeMessage) async -> Bool {
        let metadata = msg.metadata ?? [:]
        guard metadata["title"].trimmedNonEmpty != nil, metadata["body"].trimmedNonEmpty != nil else {
            await reportFailure(cause: "The Mac's notification has no title or body. Refresh Activity on the Mac to repair its notification publication.")
            return false
        }
        guard let eventID = metadata["userInfo.eventId"],
              NativeAgentDeviceEventIdentity.isCanonical(eventID) else {
            await reportFailure(cause: "The Mac's notification has no canonical event identity. Refresh Activity on the Mac to repair its notification publication.")
            return false
        }
        return await iCloudSyncEngine.shared.sendNotificationReceipt(
            eventID: eventID, notificationDate: msg.timestamp, channel: "icloud_bridge_record")
    }

    private static func reportFailure(cause: String) async {
        await MainActor.run {
            iCloudSyncEngine.shared.syncError = PhoneNoticeCauses.shared.noted(
                "An alert record from your Mac arrived incomplete, so this \(PhoneDevice.name) didn't confirm it to your Mac. Refresh Activity on your Mac to republish it.",
                cause: cause)
        }
    }
}
