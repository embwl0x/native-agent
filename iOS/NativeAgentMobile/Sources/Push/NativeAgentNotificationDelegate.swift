import Foundation
import UserNotifications
import NativeAgentShared
import Dispatch
// Blueprint: | `NativeAgentNotificationDelegate.swift` | Foreground notification presentation, response handling and opening a chat or digest without claiming sight of an answer |

final class NativeAgentNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let destination = PhoneDestination(notification: notification.request.content.userInfo)
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            let room = PhoneRoom.shared
            let current = AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests)
            let visible: Bool
            switch destination.place {
            case .ask(let id): visible = PhoneRequests.shared.visibleAskID == id && room.covering == nil && !room.isDrawerOpen
            case .chat(let id): visible = ChatStore.inFront == id
            default: visible = false
            }
            let here = destination.pairing == nil || destination.pairing == current
            done(here && visible ? [] : NativeAgentNotificationDelegatePresentation.foregroundPresentationOptions)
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
                if action.action == MobileNotificationRouting.reply {
                    await MobileNotificationActions.handle(action)
                    done()
                } else {
                    done()
                    await MobileNotificationActions.handle(action)
                }
            }
            return
        }
        guard NativeAgentNotificationDelegatePresentation.shouldRouteUserResponse(
            actionIdentifier: response.actionIdentifier
        ) else {
            DispatchQueue.main.async { done() }
            return
        }
        Task { @MainActor in
            PhoneDestinations.shared.open(action.destination)
            done()
        }
    }
}
