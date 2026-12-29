import PersistenceCore
// Blueprint: | `TelegramDestination.swift` | Telegram chat and forum-topic destination identity. |

public struct TelegramDestination: Sendable, Hashable {
    public var chatId: Int
    public var threadId: Int?

    public init(chatId: Int, threadId: Int? = nil) {
        self.chatId = chatId
        self.threadId = threadId
    }

    var address: [(String, Int)] {
        var address = [("chat_id", chatId)]
        if let threadId { address.append(("message_thread_id", threadId)) }
        return address
    }

    var fields: [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: address.map { ($0.0, JSONValue.int(Int64($0.1))) })
    }

    public static func chat(_ chatId: Int) -> TelegramDestination {
        TelegramDestination(chatId: chatId)
    }

    public static func topicThreadId(inMessageObject obj: [String: JSONValue]?) -> Int? {
        guard let obj else { return nil }
        guard case .bool(true)? = obj["is_topic_message"] else { return nil }
        return obj["message_thread_id"]?.integerValue.flatMap(Int.init(exactly:))
    }
}
