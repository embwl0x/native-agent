import PersistenceCore
// Blueprint: | `TelegramDestination.swift` | Telegram chat and forum-topic destination identity. |

public struct TelegramDestination: Sendable, Hashable {
    public var chatId: Int
    public var threadId: Int?

    public init(chatId: Int, threadId: Int? = nil) {
        self.chatId = chatId
        self.threadId = threadId
    }

    /// Use a chat-only destination only when the claim, configuration or tool route carries no topic.
    public static func chat(_ chatId: Int) -> TelegramDestination {
        TelegramDestination(chatId: chatId)
    }

    /// Count message_thread_id only when is_topic_message is true; callback replies must stay with the button's topic.
    public static func topicThreadId(inMessageObject obj: [String: JSONValue]?) -> Int? {
        guard let obj else { return nil }
        guard case .bool(true)? = obj["is_topic_message"] else { return nil }
        return obj["message_thread_id"]?.integerValue.flatMap(Int.init(exactly:))
    }
}
