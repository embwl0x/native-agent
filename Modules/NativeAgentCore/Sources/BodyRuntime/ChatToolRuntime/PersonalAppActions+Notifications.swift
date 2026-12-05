import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
// Blueprint: | `PersonalAppActions+Notifications.swift` | Mac and phone notification schemas and bindings |

private struct MacNotifyArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Optional short notification title; omit and it is my name.")
    static let messageField = DoorFieldDescriptor.string("message", "Notification body text (required).", required: true)
    static let subtitleField = DoorFieldDescriptor.string("subtitle", "Optional subtitle shown between title and body.")
    static let doorFields = [titleField, messageField, subtitleField]
    let title: String?
    let message: String
    let subtitle: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.string(Self.titleField)
        message = try door.requiredString(Self.messageField)
        subtitle = try door.string(Self.subtitleField)
    }

    var wire: [String: JSONValue] {
        [
            Self.titleField.name: title.map(JSONValue.string),
            Self.messageField.name: .string(message),
            Self.subtitleField.name: subtitle.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

private struct PhoneRequestArgs: PersonalIntegrationArgs {
    static let kindField = DoorFieldDescriptor("kind", ToolSchema.enumStringSchema(["location.current", "photo.pick", "photo.capture"], "What to ask for."), required: true)
    static let paramsField = DoorFieldDescriptor.emptyObject("params", description: "Leave empty.")
    static let waitSecondsField = DoorFieldDescriptor("wait_seconds", ToolSchema.intSchema("Seconds to wait (1–120; default 60).", minimum: 1, maximum: 120), required: false)
    static let doorFields = [kindField, paramsField, waitSecondsField]
    let kind: String
    let params: [String: JSONValue]?
    let waitSeconds: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredString(Self.kindField)
        params = try door.objectValue(Self.paramsField)
        waitSeconds = try door.numberLiteral(Self.waitSecondsField)
    }

    var wire: [String: JSONValue] {
        [
            Self.kindField.name: .string(kind),
            Self.paramsField.name: params.map(JSONValue.object),
            Self.waitSecondsField.name: waitSeconds?.wire,
        ].compactMapValues { $0 }
    }
}

private struct MobileNotifyArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Optional short notification title; omit and it is my name.")
    static let messageField = DoorFieldDescriptor.string("message", "Notification body text (required).", required: true)
    static let subtitleField = DoorFieldDescriptor.string("subtitle", "Optional subtitle.")
    static let sourceField = DoorFieldDescriptor.string("source", "Optional source tag for tracking (e.g. 'calendar_reminder').")
    static let doorFields = [titleField, messageField, subtitleField, sourceField]
    let title: String?
    let message: String
    let subtitle: String?
    let source: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.string(Self.titleField)
        message = try door.requiredString(Self.messageField)
        subtitle = try door.string(Self.subtitleField)
        source = try door.string(Self.sourceField)
    }

    var wire: [String: JSONValue] {
        [
            Self.titleField.name: title.map(JSONValue.string),
            Self.messageField.name: .string(message),
            Self.subtitleField.name: subtitle.map(JSONValue.string),
            Self.sourceField.name: source.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

extension PersonalAppActions {
    static func notificationActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacNotifyArgs.self, name: "mac_notify",
                run: MacNotifyArgs.run,
                toolClass: .write, capabilities: [.externalSend, .notification, .toolCall],
                macIntegration: .init(MacIntegrationID.notifyMac, .write),
                description: """
                    Let the user know when something happens by posting a notification on this Mac. Requires Mac Notifications -> Write permission. \
                    Use for short, actionable alerts, not as a substitute for chat.
                    """
            ),
            ActionDescriptor(PhoneRequestArgs.self, name: "phone_request",
                run: PhoneRequestArgs.run,
                toolClass: .read, capabilities: [.externalSend, .notification, .toolCall],
                macIntegration: .init(MacIntegrationID.notifyMobile, .write),
                description: """
                    Ask the paired iPhone for its current location or a photo chosen or taken by the user. Open NativeAgent on the phone to \
                    respond. Waits for a result; phone permissions apply.
                    """
            ),
            ActionDescriptor(MobileNotifyArgs.self, name: "mobile_notify",
                run: MobileNotifyArgs.run,
                toolClass: .write, capabilities: [.externalSend, .notification, .toolCall],
                macIntegration: .init(MacIntegrationID.notifyMobile, .write),
                description: """
                    Reach the user when something happens by sending a notification to their paired iPhone. Requires iPhone Notifications -> Write permission. \
                    Use sparingly; these wake the phone.
                    """
            ),
        ]
    }
}
