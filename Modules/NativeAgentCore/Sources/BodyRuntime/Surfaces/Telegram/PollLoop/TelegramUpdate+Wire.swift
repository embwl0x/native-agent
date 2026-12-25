import PersistenceCore
// Blueprint: | `TelegramUpdate+Wire.swift` | Telegram message, update and poll decoding with exact numeric identity; an edit is read as its message, and a message holds the parts that belong to it |

private extension KeyedDecodingContainer where Key == JSONKey {
    func jsonValue(for key: String) -> JSONValue? {
        (try? decodeIfPresent(JSONValue.self, forKey: JSONKey(key))) ?? nil
    }

    func integer(for key: String) -> Int? {
        jsonValue(for: key)?.integerValue.flatMap(Int.init(exactly:))
    }

    func extras(excluding knownKeys: Set<String>) -> JSONValue? {
        var unknown = unknownFields(excluding: knownKeys)
        if case .object(let explicit)? = jsonValue(for: "extras") {
            for (key, value) in explicit { unknown[key] = value }
        }
        return unknown.isEmpty ? nil : .object(unknown)
    }
}

public struct TelegramMessage: Sendable, Codable, Equatable {
    public var messageId: Int
    public var chatId: Int
    public var chatType: String?
    public var messageThreadId: Int?
    public var fromUserId: Int?
    var fromName: String?
    public var text: String?
    public var replyTo: TelegramReplyContext?
    public var date: Int
    public var extras: JSONValue?
    var parts: [TelegramMessage]? = nil
    var isLate: Bool? = nil
    var before: String? = nil

    public init(
        messageId: Int,
        chatId: Int,
        chatType: String? = nil,
        messageThreadId: Int? = nil,
        fromUserId: Int? = nil,
        text: String? = nil,
        replyTo: TelegramReplyContext? = nil,
        date: Int = 0,
        extras: JSONValue? = nil
    ) {
        self.messageId = messageId
        self.chatId = chatId
        self.chatType = chatType
        self.messageThreadId = messageThreadId
        self.fromUserId = fromUserId
        self.text = text
        self.replyTo = replyTo
        self.date = date
        self.extras = extras
    }

    public var destination: TelegramDestination {
        TelegramDestination(chatId: chatId, threadId: messageThreadId)
    }

    private static let knownKeys: Set<String> = [
        "message_id", "messageId",
        "chat", "chatId", "chatType",
        "message_thread_id", "messageThreadId", "is_topic_message",
        "from", "fromUserId", "fromName",
        "text", "reply_to_message", "replyTo",
        "date", "extras",
        "parts", "isLate", "before",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: JSONKey.self)
        self.parts = try c.decodeIfPresent([TelegramMessage].self, forKey: JSONKey("parts"))
        self.isLate = try c.decodeIfPresent(Bool.self, forKey: JSONKey("isLate"))
        self.before = try c.decodeIfPresent(String.self, forKey: JSONKey("before"))
        self.messageId = c.integer(for: "message_id") ?? c.integer(for: "messageId") ?? 0

        if let chat = c.jsonValue(for: "chat"), case .object(let obj) = chat {
            self.chatId = obj["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? 0
            if case .string(let t)? = obj["type"] {
                self.chatType = t
            } else {
                self.chatType = nil
            }
        } else {
            self.chatId = c.integer(for: "chatId") ?? 0
            self.chatType = {
                guard let v = c.jsonValue(for: "chatType"), case .string(let t) = v else { return nil }
                return t
            }()
        }
        if let wireThread = c.integer(for: "message_thread_id") {
            let isTopic: Bool = {
                guard let v = c.jsonValue(for: "is_topic_message"), case .bool(let b) = v else { return false }
                return b
            }()
            self.messageThreadId = isTopic ? wireThread : nil
        } else {
            self.messageThreadId = c.integer(for: "messageThreadId")
        }
        if let from = c.jsonValue(for: "from"), case .object(let obj) = from {
            self.fromName = TelegramReplyContext.name(of: obj)
            self.fromUserId = obj["id"]?.integerValue.flatMap(Int.init(exactly:))
        } else {
            self.fromName = c.jsonValue(for: "fromName")?.stringValue
            self.fromUserId = c.integer(for: "fromUserId")
        }
        self.text = {
            guard let v = c.jsonValue(for: "text"), case .string(let s) = v else { return nil }
            return s
        }()
        self.replyTo = TelegramReplyContext.fromTelegramJSON(c.jsonValue(for: "reply_to_message"))
            ?? TelegramReplyContext.fromTelegramJSON(c.jsonValue(for: "replyTo"))
        self.date = c.integer(for: "date") ?? 0

        self.extras = c.extras(excluding: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: JSONKey.self)
        try c.encode(messageId, forKey: JSONKey("messageId"))
        try c.encode(chatId, forKey: JSONKey("chatId"))
        try c.encodeIfPresent(chatType, forKey: JSONKey("chatType"))
        try c.encodeIfPresent(messageThreadId, forKey: JSONKey("messageThreadId"))
        try c.encodeIfPresent(fromUserId, forKey: JSONKey("fromUserId"))
        try c.encodeIfPresent(fromName, forKey: JSONKey("fromName"))
        try c.encodeIfPresent(text, forKey: JSONKey("text"))
        try c.encodeIfPresent(replyTo, forKey: JSONKey("replyTo"))
        try c.encode(date, forKey: JSONKey("date"))
        try c.encodeIfPresent(parts, forKey: JSONKey("parts"))
        try c.encodeIfPresent(isLate, forKey: JSONKey("isLate"))
        try c.encodeIfPresent(before, forKey: JSONKey("before"))
        try c.encodeUnknownFields(extras, excluding: Self.knownKeys)
    }
}

public struct TelegramUpdate: Sendable, Codable, Equatable {
    public var updateId: Int
    var hasValidInboxID: Bool { updateId >= -(1 << 56) && nextOffset != nil }
    var nextOffset: Int? {
        let (next, overflow) = max(updateId, through ?? updateId).addingReportingOverflow(1)
        return overflow ? nil : next
    }
    public var message: TelegramMessage?
    public var callbackQuery: JSONValue?
    public var extras: JSONValue?
    var through: Int? = nil
    var isEdit: Bool? = nil

    public init(
        updateId: Int,
        message: TelegramMessage? = nil,
        callbackQuery: JSONValue? = nil,
        extras: JSONValue? = nil
    ) {
        self.updateId = updateId
        self.message = message
        self.callbackQuery = callbackQuery
        self.extras = extras
    }

    private static let knownKeys: Set<String> = [
        "update_id", "updateId",
        "message", "edited_message", "isEdit", "through",
        "callback_query", "callbackQuery",
        "extras",
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: JSONKey.self)
        guard let id = c.integer(for: "update_id") ?? c.integer(for: "updateId"),
              id >= -(1 << 56), id < Int.max else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid Telegram update ID"))
        }
        self.updateId = id
        let edited = try c.decodeIfPresent(TelegramMessage.self, forKey: JSONKey("edited_message"))
        self.message = try c.decodeIfPresent(TelegramMessage.self, forKey: JSONKey("message")) ?? edited
        self.isEdit = try edited != nil ? true : c.decodeIfPresent(Bool.self, forKey: JSONKey("isEdit"))
        self.through = c.integer(for: "through")
        self.callbackQuery = c.jsonValue(for: "callback_query") ?? c.jsonValue(for: "callbackQuery")

        self.extras = c.extras(excluding: Self.knownKeys)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: JSONKey.self)
        try c.encode(updateId, forKey: JSONKey("updateId"))
        try c.encodeIfPresent(message, forKey: JSONKey("message"))
        try c.encodeIfPresent(callbackQuery, forKey: JSONKey("callbackQuery"))
        try c.encodeIfPresent(through, forKey: JSONKey("through"))
        try c.encodeIfPresent(isEdit, forKey: JSONKey("isEdit"))
        try c.encodeUnknownFields(extras, excluding: Self.knownKeys)
    }
}

public struct TelegramPollResult: Sendable, Equatable {
    public var updates: [TelegramUpdate]
    public var nextOffset: Int
    public init(updates: [TelegramUpdate], nextOffset: Int) {
        self.updates = updates
        self.nextOffset = nextOffset
    }
}
