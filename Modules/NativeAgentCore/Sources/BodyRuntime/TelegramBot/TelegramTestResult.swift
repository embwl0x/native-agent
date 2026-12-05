// Blueprint: | `TelegramTestResult.swift` | Telegram setup send result and destination decoding. |

public struct TelegramTestResult: Sendable, Decodable, Equatable {
    public let chatId: Int
    public let messageId: Int

    enum CodingKeys: String, CodingKey { case chat, id, messageId = "message_id" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        messageId = try values.decode(Int.self, forKey: .messageId)
        chatId = try values.nestedContainer(keyedBy: CodingKeys.self, forKey: .chat)
            .decode(Int.self, forKey: .id)
    }
}
