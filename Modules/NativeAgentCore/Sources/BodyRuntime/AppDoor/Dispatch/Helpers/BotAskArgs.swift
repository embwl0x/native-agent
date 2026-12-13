// Blueprint: | `BotAskArgs.swift` | Declared arguments for `BotAskArgs` |

struct BotAskArgs: StandingBotArgs {
    static let idField = BotDeleteArgs.idField.nullable()
    static let questionField = DoorFieldDescriptor.string("question", "Follow-up message.", required: true)
    static let doorFields = [idField, questionField]

    let id: String?
    let question: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.string(Self.idField)
        question = try door.string(Self.questionField)!
    }
}
