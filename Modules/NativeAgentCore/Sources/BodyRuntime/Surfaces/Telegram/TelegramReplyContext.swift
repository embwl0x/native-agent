import Foundation
import PersistenceCore
// Blueprint: | `TelegramReplyContext.swift` | Quoted Telegram message identity and preview text. |

public struct TelegramReplyContext: Sendable, Codable, Equatable {
    public var messageId: Int
    public var chatId: Int?
    public var chatType: String?
    public var fromUserId: Int?
    public var fromIsBot: Bool?
    public var text: String?
    public var caption: String?
    public var date: Int?

    public init(
        messageId: Int,
        chatId: Int? = nil,
        chatType: String? = nil,
        fromUserId: Int? = nil,
        fromIsBot: Bool? = nil,
        text: String? = nil,
        caption: String? = nil,
        date: Int? = nil
    ) {
        self.messageId = messageId
        self.chatId = chatId
        self.chatType = chatType
        self.fromUserId = fromUserId
        self.fromIsBot = fromIsBot
        self.text = text
        self.caption = caption
        self.date = date
    }

    public var previewText: String? {
        let candidates = [text, caption]
        for candidate in candidates {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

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

        return TelegramReplyContext(
            messageId: messageId,
            chatId: chatObj?["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? obj["chatId"]?.integerValue.flatMap(Int.init(exactly:)),
            chatType: chatObj?["type"]?.stringValue ?? obj["chatType"]?.stringValue,
            fromUserId: fromObj?["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? obj["fromUserId"]?.integerValue.flatMap(Int.init(exactly:)),
            fromIsBot: fromObj?["is_bot"]?.boolValue ?? obj["fromIsBot"]?.boolValue,
            text: obj["text"]?.stringValue,
            caption: obj["caption"]?.stringValue,
            date: obj["date"]?.integerValue.flatMap(Int.init(exactly:))
        )
    }
}
