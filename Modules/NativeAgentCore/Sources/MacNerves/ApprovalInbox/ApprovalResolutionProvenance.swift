import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ApprovalResolutionProvenance.swift` | Verified approval decision origin and checked provenance coding |

/// Distinct remote origins let the inbox bind transport authority under its decision-write lock; labels cannot confer it.
public enum ApprovalResolutionProvenance: Sendable, Equatable {
    case local(decidedBy: String)
    case telegram(chatID: String, userID: String)
    case signedIOS(clientID: String, decidedBy: String)
    indirect case userMessage(sessionID: String, messageID: String, door: ApprovalResolutionProvenance)

    public static let schema = "approval-resolution-provenance.v1"

    public var decidedBy: String {
        switch self {
        case .local(let decidedBy), .signedIOS(_, let decidedBy):
            return decidedBy
        case .telegram:
            return "telegram_verified_user"
        case .userMessage:
            return "agent_on_person_message"
        }
    }

    public var transport: ApprovalResolutionProvenance {
        if case .userMessage(_, _, let door) = self { return door }
        return self
    }

    var messageDoorName: String {
        switch self {
        case .local: "Mac chat"
        case .signedIOS: "your paired iPhone"
        case .telegram: "Telegram"
        case .userMessage: "a decision from a user message"
        }
    }

    public var messageAttribution: String? {
        guard case .userMessage(_, _, let door) = self else { return nil }
        return "Decided by the agent from your message, through \(door.messageDoorName)."
    }

    var isRemote: Bool {
        switch self {
        case .telegram, .signedIOS: true
        case .local: false
        case .userMessage(_, _, let door): door.isRemote
        }
    }

    var channel: String {
        switch self {
        case .local: "local"
        case .telegram: "telegram"
        case .signedIOS: "ios_signed"
        case .userMessage: "person_message"
        }
    }

    init?(json: JSONValue) {
        guard case .object(let object) = json,
              object["schema"] == .string(Self.schema),
              case .string(let channel)? = object["channel"],
              case .string(let decidedBy)? = object["decidedBy"],
              !decidedBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        switch channel {
        case "person_message":
            guard decidedBy == "agent_on_person_message",
                  case .string(let sessionID)? = object["sessionID"],
                  NativeAgentChatSessionID.normalizedPathComponent(sessionID) == sessionID,
                  case .string(let messageID)? = object["messageID"], !messageID.isEmpty,
                  case .object(let doorFields)? = object["door"], doorFields["channel"] != .string("person_message"),
                  let door = Self(json: .object(doorFields)) else { return nil }
            self = .userMessage(sessionID: sessionID, messageID: messageID, door: door)
        case "local":
            self = .local(decidedBy: decidedBy)
        case "ios_signed":
            guard case .string(let clientID)? = object["clientID"],
                  !clientID.isEmpty else { return nil }
            self = .signedIOS(clientID: clientID, decidedBy: decidedBy)
        case "telegram":
            guard case .string(let chatID)? = object["chatID"],
                  case .string(let userID)? = object["userID"],
                  !chatID.isEmpty, !userID.isEmpty else { return nil }
            self = .telegram(chatID: chatID, userID: userID)
        default:
            return nil
        }
        guard object["remote"] == .bool(isRemote) else { return nil }
    }

    func toJSON() -> JSONValue {
        var object: [String: JSONValue] = [
            "schema": .string(Self.schema),
            "channel": .string(channel),
            "decidedBy": .string(decidedBy),
            "remote": .bool(isRemote),
        ]
        if case .telegram(let chatID, let userID) = self {
            object["chatID"] = .string(chatID)
            object["userID"] = .string(userID)
        }
        if case .signedIOS(let clientID, _) = self {
            object["clientID"] = .string(clientID)
            if clientID.count == 64 {
                object["deviceID"] = .string(clientID)
            }
        }
        if case .userMessage(let sessionID, let messageID, let door) = self {
            object["sessionID"] = .string(sessionID)
            object["messageID"] = .string(messageID)
            object["door"] = door.toJSON()
        }
        return .object(object)
    }
}

extension ApprovalResolutionProvenance {
    /// Who decided, read from the user's own act at the door the user tapped: the Mac, the paired phone its router verified, or Telegram's
    /// verified sender in its chat. Nil when that door verified no one (a phone tap with no device, a Telegram tap with no sender or chat)
    /// or the act was no tap: nothing is invented, so no approval is answered.
    public init?(personAct: PersonAct) {
        func named(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        switch personAct.door {
        case "mac": self = .local(decidedBy: "mac_ui")
        case "phone":
            guard let device = named(personAct.device) else { return nil }
            self = .signedIOS(clientID: device, decidedBy: "ios_signed_operator")
        case "telegram":
            guard let chat = named(personAct.chat), let sender = named(personAct.device) else { return nil }
            self = .telegram(chatID: chat, userID: sender)
        default: return nil
        }
    }
}
