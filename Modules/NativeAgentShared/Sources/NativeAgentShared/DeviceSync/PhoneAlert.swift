import Foundation
// Blueprint: | `PhoneAlert.swift` | The only words outside a phone alert, from the agent's name, kind, count and due time, even for an old letter or one the phone cannot read |

public struct PhoneAlert: Sendable {
    public let title: String
    public let body: String

    public init(name: String?, letter: BridgeMessage) {
        self.init(name: name, info: letter.metadata ?? [:], prefix: "userInfo.")
    }

    public init(name: String?, info: [String: String]) {
        self.init(name: name, info: info, prefix: "")
    }

    private init(name: String?, info: [String: String], prefix: String) {
        title = NativeAgentIdentity.displayName(name)
        let kind = info[prefix + "kind"]
        let unknown = "I have something for you."
        switch info[prefix + "source"] {
        case "icloud_chat_reply":
            switch kind {
            case "error": body = "I couldn’t finish my answer"
            case "cancelled": body = "I stopped answering"
            case "reply": body = "Your answer is ready"
            default: body = unknown
            }
        case "requested_result": body = "Your answer is ready"
        case "chat.post": body = "I wrote to you"
        case "dream_cycle": body = info[prefix + "urgency"] == "urgent" ? "My dream didn’t finish." : "I dreamed."
        case "needs_user": body = "I have a question for you on Desk."
        case "approval": body = "I need your approval."
        case "intention":
            if let due = info[prefix + "due"].flatMap(NativeTimestampFormat.parsePlainISO8601) {
                body = "Your reminder, due " + due.formatted(date: .abbreviated, time: .shortened)
            } else { body = "Your reminder" }
        case "phone_request":
            switch kind.flatMap(PhoneRequest.Kind.init(rawValue:)) {
            case .currentLocation: body = "Share where you are?"
            case .capturePhoto: body = "Take a photo for me?"
            case .pickPhoto: body = "Choose a photo for me?"
            default: body = "I have a request for you."
            }
        case "inbox_digest":
            if let count = info[prefix + "count"].flatMap(Int.init), count > 1 {
                body = kind == "answers" ? "\(count) answers are ready" : "I left you \(count) updates in Inbox."
            } else { body = "I left you an update in Inbox." }
        case "notification_preparation_failed": body = "Open NativeAgent to find this update."
        case "reply_waiting": body = "I kept your reply on this \(PhoneDevice.name). Check Chat for its status."
        case "reply_unsaved": body = "I couldn’t save your reply on this \(PhoneDevice.name)."
        case "launch_test": body = "I can send notifications on this \(PhoneDevice.name)."
        default: body = unknown
        }
    }
}
