import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `PersonalAppActions+Notifications.swift` | Mac and phone notification schemas and bindings |

private struct MacNotifyArgs: ForwardedIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Optional short notification title; omit and it is my name.")
    static let messageField = DoorFieldDescriptor.string("message", "Notification body text (required).", required: true)
    static let subtitleField = DoorFieldDescriptor.string("subtitle", "Optional subtitle shown between title and body.")
    static let doorFields = [titleField, messageField, subtitleField]
    let wire: [String: JSONValue]
}

private struct PhoneRequestArgs: ForwardedIntegrationArgs {
    static let kindField = DoorFieldDescriptor("kind", ToolSchema.enumStringSchema(["location.current", "photo.pick", "photo.capture", "withdraw"],
        "What to ask for; withdraw takes back an ask still waiting on the phone."), required: true)
    static let whyField = DoorFieldDescriptor.string("why", "Optional: one short sentence the user reads with the ask, in my words.")
    static let requestIDField = DoorFieldDescriptor.string("request_id", "For withdraw: the request_id the ask returned.")
    static let paramsField = DoorFieldDescriptor.emptyObject("params", description: "Leave empty.")
    static let waitSecondsField = DoorFieldDescriptor("wait_seconds", ToolSchema.intSchema(
        "Seconds I stay for the answer when the phone is open now (1–120; default 60). The ask stands after that.", minimum: 1), required: false)
    static let doorFields = [kindField, whyField, requestIDField, paramsField, waitSecondsField]
    let wire: [String: JSONValue]
}

private struct MobileNotifyArgs: ForwardedIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Optional short notification title; omit and it is my name.")
    static let messageField = DoorFieldDescriptor.string("message", "Notification body text (required).", required: true)
    static let subtitleField = DoorFieldDescriptor.string("subtitle", "Optional subtitle.")
    static let sourceField = DoorFieldDescriptor.string("source", "Optional source tag for tracking (e.g. 'calendar_reminder').")
    static let doorFields = [titleField, messageField, subtitleField, sourceField]
    let wire: [String: JSONValue]
}

extension PersonalAppActions {
    static func notificationActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacNotifyArgs.self, name: "mac_notify", answers: NoticeDelivery.self,
                run: MacNotifyArgs.run,
                toolClass: .write, capabilities: [.externalSend, .notification, .toolCall],
                macIntegration: .init(MacIntegrationID.notifyMac, .write),
                description: """
                    Send a notification on this Mac; lets the user know when something happens. Requires Mac Notifications -> Write permission. \
                    Use for short, actionable alerts, not as a substitute for chat.
                    """
            ),
            ActionDescriptor(PhoneRequestArgs.self, name: "phone_request", answers: PhoneAnswer.self,
                run: PhoneRequestArgs.run,
                toolClass: .read, capabilities: [.externalSend, .notification, .toolCall],
                macIntegration: .init(MacIntegrationID.notifyMobile, .write),
                description: """
                    Ask the user, on their paired iPhone, for where they are or for a photo they choose or take. The phone need not be open: the \
                    ask alerts them, stands until they answer or it is withdrawn, and its answer returns to this conversation. Phone permissions apply.
                    """
            ),
            ActionDescriptor(MobileNotifyArgs.self, name: "mobile_notify", answers: NoticeDelivery.self,
                run: MobileNotifyArgs.run,
                toolClass: .write, capabilities: [.externalSend, .notification, .toolCall],
                macIntegration: .init(MacIntegrationID.notifyMobile, .write),
                description: """
                    Send a notification to the iPhone; reaches the user when something happens, on their paired phone. Requires iPhone Notifications -> Write permission. \
                    Use sparingly; these wake the phone.
                    """
            ),
        ]
    }
}
