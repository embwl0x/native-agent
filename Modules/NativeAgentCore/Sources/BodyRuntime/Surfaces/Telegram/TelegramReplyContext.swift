import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `TelegramReplyContext.swift` | The Telegram message another one answers: its number, who sent it, its words and the rest of it as Telegram gave it |

public struct TelegramReplyContext: Sendable, Codable, Equatable {
    public var messageId: Int
    public var chatId: Int?
    public var chatType: String?
    public var fromUserId: Int?
    public var fromIsBot: Bool?
    public var fromName: String?
    public var text: String?
    public var caption: String?
    public var date: Int?
    public var extras: JSONValue?

    public init(
        messageId: Int,
        chatId: Int? = nil,
        chatType: String? = nil,
        fromUserId: Int? = nil,
        fromIsBot: Bool? = nil,
        fromName: String? = nil,
        text: String? = nil,
        caption: String? = nil,
        date: Int? = nil,
        extras: JSONValue? = nil
    ) {
        self.messageId = messageId
        self.chatId = chatId
        self.chatType = chatType
        self.fromUserId = fromUserId
        self.fromIsBot = fromIsBot
        self.fromName = fromName
        self.text = text
        self.caption = caption
        self.date = date
        self.extras = extras
    }

    public var previewText: String? {
        let candidates = [text, caption]
        for candidate in candidates {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    static func name(of user: [String: JSONValue]) -> String? {
        InHand.writer([user["first_name"], user["last_name"]].compactMap { $0?.stringValue }.joined(separator: " "))
            ?? InHand.writer(user["username"]?.stringValue)
    }

    private static let knownKeys: Set<String> = [
        "message_id", "messageId", "chat", "chatId", "chatType", "from", "fromUserId", "fromIsBot", "fromName",
        "text", "caption", "date", "reply_to_message", "extras",
    ]

    static func fromTelegramJSON(_ value: JSONValue?) -> TelegramReplyContext? {
        guard case .object(let obj)? = value else { return nil }
        let messageId = obj["message_id"]?.integerValue.flatMap(Int.init(exactly:))
            ?? obj["messageId"]?.integerValue.flatMap(Int.init(exactly:))
            ?? 0
        guard messageId > 0 else { return nil }

        let chatObj: [String: JSONValue]?
        if case .object(let nested)? = obj["chat"] {
            chatObj = nested
        } else {
            chatObj = nil
        }
        let fromObj: [String: JSONValue]?
        if case .object(let nested)? = obj["from"] {
            fromObj = nested
        } else {
            fromObj = nil
        }

        var extras = obj["extras"]?.objectValue ?? [:]
        for (key, value) in obj where !knownKeys.contains(key) { extras[key] = value }
        return TelegramReplyContext(
            messageId: messageId,
            chatId: chatObj?["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? obj["chatId"]?.integerValue.flatMap(Int.init(exactly:)),
            chatType: chatObj?["type"]?.stringValue ?? obj["chatType"]?.stringValue,
            fromUserId: fromObj?["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? obj["fromUserId"]?.integerValue.flatMap(Int.init(exactly:)),
            fromIsBot: fromObj?["is_bot"]?.boolValue ?? obj["fromIsBot"]?.boolValue,
            fromName: extras["sender_chat"]?.objectValue?["title"]?.stringValue ?? fromObj.flatMap(name(of:)) ?? obj["fromName"]?.stringValue,
            text: obj["text"]?.stringValue,
            caption: obj["caption"]?.stringValue,
            date: obj["date"]?.integerValue.flatMap(Int.init(exactly:)),
            extras: extras.isEmpty ? nil : .object(extras)
        )
    }
}
