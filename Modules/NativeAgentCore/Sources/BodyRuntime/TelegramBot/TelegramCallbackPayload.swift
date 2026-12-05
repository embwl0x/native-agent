import PersistenceCore
// Blueprint: | `TelegramCallbackPayload.swift` | Shared Telegram callback envelope identity and command admission. |

struct TelegramCallbackPayload<Command> {
    let callbackId: String
    let command: Command
    let chatId: Int
    let threadId: Int?
    let messageId: Int
    let fromUserId: Int?

    init?(_ raw: JSONValue, parseData: (String) -> Command?) {
        guard case .object(let object) = raw,
              case .string(let callbackId)? = object["id"],
              case .string(let data)? = object["data"],
              let command = parseData(data),
              case .object(let message)? = object["message"],
              case .object(let chat)? = message["chat"],
              let chatId = (chat["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? chat["id"]?.stringValue.flatMap(Int.init)),
              let messageId = (message["message_id"]?.integerValue.flatMap(Int.init(exactly:)) ?? message["message_id"]?.stringValue.flatMap(Int.init))
                ?? (message["messageId"]?.integerValue.flatMap(Int.init(exactly:)) ?? message["messageId"]?.stringValue.flatMap(Int.init)) else {
            return nil
        }
        self.callbackId = callbackId
        self.command = command
        self.chatId = chatId
        self.threadId = TelegramDestination.topicThreadId(inMessageObject: message)
        self.messageId = messageId
        if case .object(let from)? = object["from"] {
            self.fromUserId = (from["id"]?.integerValue.flatMap(Int.init(exactly:)) ?? from["id"]?.stringValue.flatMap(Int.init))
        } else {
            self.fromUserId = nil
        }
    }
}
