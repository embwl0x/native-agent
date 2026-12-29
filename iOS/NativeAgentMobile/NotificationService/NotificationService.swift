import Foundation
import UserNotifications
import Synchronization
import NativeAgentShared
// Blueprint: | `NotificationService.swift` | Prepares each received alert: where it leads, whose words it carries, what a locked phone shows, and which earlier alerts the user already knows |

final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = Mutex(())
    private var handler: ((UNNotificationContent) -> Void)?
    private var prepared: UNNotificationContent?
    private var preparing: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                            withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        nonisolated(unsafe) let content = request.content
        lock.withLock { _ in
            handler = contentHandler
            prepared = Self.unrouted(content)
        }
        let task = Task {
            var alert: UNNotificationContent
            var pairing: String?
            do {
                let routed = try await MobileNotificationRouting.resolvingCloudKitRouting(content)
                alert = routed.content
                pairing = routed.pairing
                retainForExpiry(alert)
                if alert.categoryIdentifier == MobileNotificationRouting.messageCategory {
                    do { alert = try await CommunicationNotification.decorate(alert, pairing: routed.pairing) }
                    catch {
                        ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] Communication notification unavailable: %@", error.localizedDescription)
                    }
                }
            } catch {
                ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] Notification routing unavailable: %@", error.localizedDescription)
                alert = Self.unrouted(content)
            }
            if let pairing {
                retainForExpiry(alert)
                do { try await ConversationHold.readForAlert(pairing: pairing) }
                catch is CancellationError {}
                catch { ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] The alert's conversation was not read: %@", error.localizedDescription) }
            }
            finish(alert)
        }
        lock.withLock { _ in
            if handler != nil { preparing = task }
            else { task.cancel() }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] Communication notification service deadline expired")
        lock.withLock { _ in preparing }?.cancel()
        finish(nil)
    }

    private func retainForExpiry(_ content: UNNotificationContent) {
        lock.withLock { _ in
            guard handler != nil else { return }
            prepared = content
        }
    }

    private static func unrouted(_ retained: UNNotificationContent) -> UNNotificationContent {
        let content = MobileNotificationRouting.plain("notification_preparation_failed")
        content.sound = retained.sound
        content.userInfo["eventId"] = NativeAgentRemoteNotificationPayload.eventID(in: retained.userInfo)
        return content
    }

    @discardableResult
    private func finish(_ content: UNNotificationContent?) -> Bool {
        var callback: ((UNNotificationContent) -> Void)?
        var result: UNNotificationContent?
        lock.withLock { _ in
            callback = handler
            result = content ?? prepared
            handler = nil
            prepared = nil
            preparing = nil
        }
        if let callback, let result {
            callback(result)
            return true
        }
        return false
    }
}
