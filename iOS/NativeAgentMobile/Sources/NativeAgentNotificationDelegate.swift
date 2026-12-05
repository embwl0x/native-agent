import Foundation
import UserNotifications
import NativeAgentShared
import Dispatch
// Blueprint: | `NativeAgentNotificationDelegate.swift` | Foreground notification presentation and response handling |

final class NativeAgentNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    // UIKit notification completion handlers must run on the main thread.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Visible conversations suppress their own alerts even before chat records arrive; other conversations retain alerts.
        let keys = ChatReplyNotificationKeys(userInfo: notification.request.content.userInfo)
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            let visible = ChatReplyNotificationPresentation.ownsVisibleConversation(keys: keys)
            done(visible ? [] : NativeAgentNotificationDelegatePresentation.foregroundPresentationOptions)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        nonisolated(unsafe) let done = completionHandler
        let action = MobileNotificationActions.Response(response)
        if action.isAction {
            Task { @MainActor in
                Task { await MobileNotificationActions.handle(action) }
                done()
            }
            return
        }
        guard NativeAgentNotificationDelegatePresentation.shouldRouteUserResponse(
            actionIdentifier: response.actionIdentifier
        ) else {
            DispatchQueue.main.async { done() }
            return
        }
        let userInfo = response.notification.request.content.userInfo
        let screen = NativeAgentRemoteNotificationPayload.string(
            directKey: "screen",
            cloudKitRecordKey: "notificationScreen",
            in: userInfo
        )
        let sessionID = NativeAgentRemoteNotificationPayload.string(
            directKey: "sessionId",
            cloudKitRecordKey: "notificationSessionId",
            in: userInfo
        )
        let taskID = NativeAgentRemoteNotificationPayload.string(
            directKey: "taskId", cloudKitRecordKey: "notificationTaskId", in: userInfo
        )
        DispatchQueue.main.async {
            // Persist before posting navigation so cold-launch views cannot miss a tap before their observer attaches.
            NativeAgentNotificationLaunchIntent.stage(screen: screen, sessionID: sessionID, taskID: taskID)
            NotificationCenter.default.post(NativeAgentNotificationLaunchIntent.Staged())
            done()
        }
    }
}
