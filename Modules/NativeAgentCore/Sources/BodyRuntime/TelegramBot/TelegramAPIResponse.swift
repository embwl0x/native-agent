// Blueprint: | `TelegramAPIResponse.swift` | Telegram Bot API envelopes, method results and structured response parameters. |

/// Telegram's structured rate-limit / migration hints. Callers can retain these instead of scraping a human-readable error string.
public struct TelegramAPIResponseParameters: Sendable, Codable, Equatable {
    public let retryAfter: Int?
    public let migrateToChatId: Int64?

    public init(retryAfter: Int? = nil, migrateToChatId: Int64? = nil) {
        self.retryAfter = retryAfter
        self.migrateToChatId = migrateToChatId
    }

    enum CodingKeys: String, CodingKey {
        case retryAfter = "retry_after"
        case migrateToChatId = "migrate_to_chat_id"
    }
}

/// The envelope retains error evidence even when the method result is malformed.
public struct TelegramAPIResponse<Result: Decodable & Sendable>: Sendable, Decodable {
    public let ok: Bool
    public let result: Result?
    public let description: String?
    public let errorCode: Int?
    public let parameters: TelegramAPIResponseParameters?

    enum CodingKeys: String, CodingKey {
        case ok, result, description, parameters
        case errorCode = "error_code"
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        ok = try values.decode(Bool.self, forKey: .ok)
        description = try values.decodeIfPresent(String.self, forKey: .description)
        errorCode = try values.decodeIfPresent(Int.self, forKey: .errorCode)
        parameters = try values.decodeIfPresent(TelegramAPIResponseParameters.self, forKey: .parameters)
        if ok { result = try values.decode(Result.self, forKey: .result) }
        else { result = nil }
    }

}

public struct TelegramAPIBotIdentity: Sendable, Codable, Equatable {
    public let username: String
}

public struct TelegramAPIMessageResult: Sendable, Codable, Equatable {
    public let messageId: Int

    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
    }
}
