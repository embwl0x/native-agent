import Foundation
import UserNotifications
import Synchronization
import NativeAgentShared
// Blueprint: | `NotificationService.swift` | Notification service extension's received alert preparation |

// Expiry races donation; one lock makes delivery exactly once and protects both retained fields.
// The notification extension retains the framework content handler and UNNotificationContent until delivery.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = Mutex(())
    private var handler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest,
                            withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        // Immutable UNNotificationContent lacks ObjC Sendable annotation; keep the framework request out of the task.
        nonisolated(unsafe) let content = request.content
        lock.withLock { _ in
            handler = contentHandler
            original = content
        }
        Task {
            let alert: UNNotificationContent
            do {
                let routed = try await MobileNotificationRouting.resolvingCloudKitRouting(content)
                retainForExpiry(routed)
                do { alert = try await CommunicationNotification.decorate(routed) }
                catch {
                    ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] Communication notification unavailable: %@", error.localizedDescription)
                    alert = Self.unavailable(routed, reason: "Notification identity could not be prepared: \(error.localizedDescription)")
                }
            }
            catch {
                ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] Notification routing unavailable: %@", error.localizedDescription)
                alert = Self.unavailable(content, reason: "Notification routing could not be read: \(error.localizedDescription)")
            }
            finish(alert)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        ModuleLog(category: "NativeAgentMobile")("[NativeAgentMobile] Communication notification service deadline expired")
        finish(nil)
    }

    private func retainForExpiry(_ content: UNNotificationContent) {
        lock.withLock { _ in if handler != nil { original = content } }
    }

    private static func unavailable(_ retained: UNNotificationContent, reason: String) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = retained.title
        content.body = "\(reason). Open NativeAgent and refresh Activity to recover this notification.\n\nRetained message: \(retained.body)"
        // Failed routing cannot truthfully advertise an approval or reply action.
        content.userInfo = ["screen": "activity", "source": "notification_preparation_failed"]
        return content
    }

    @discardableResult
    private func finish(_ content: UNNotificationContent?) -> Bool {
        var callback: ((UNNotificationContent) -> Void)?
        var result: UNNotificationContent?
        lock.withLock { _ in
            callback = handler
            result = content ?? original.map { Self.unavailable($0, reason: "Notification preparation did not finish before iOS's deadline") }
            handler = nil
            original = nil
        }
        if let callback, let result {
            callback(result)
            return true
        }
        return false
    }
}
