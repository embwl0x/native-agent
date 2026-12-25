import PersistenceCore
// Blueprint: | `ChatAnswers.swift` | `ChatPosted`, `ReplySent`, `ReplyAttached`, `ChoiceHeld`: what chat.post, chat_reply, reply.attach and chat.working_memory answer |

struct ChatPosted: DoorAnswer {
    let sessionID: String
    let runID: String
    let messageID: String
    var destinations: [String: String]?
    var carried: String?
    var leftOut: [String]?
    var knock: String?
    var knockID: String
    var knockError: String?
    var duplicate: Bool?
    var detail: String?
    let messageFacts: JSONValue
}

struct ReplySent: DoorAnswer {
    let sessionID: String
    let messageID: String
    let title: String
    let delivery: String
    let message: String
    let detail: String?
    let messageFacts: JSONValue
}

struct ReplyAttached: DoorAnswer {
    struct Picture: DoorAnswer {
        let number: Int
        var attached: String?
        var ref: String?
        var version: Int?
        var already: Bool?
        var refusal: JSONValue?
    }

    let attached: String?
    let ref: String?
    let version: Int?
    let leftOut: [String]?
    let detail: String
    var pictures: [Picture]?
}

struct ChoiceHeld: DoorAnswer {
    let held: Bool
    let detail: String
}
