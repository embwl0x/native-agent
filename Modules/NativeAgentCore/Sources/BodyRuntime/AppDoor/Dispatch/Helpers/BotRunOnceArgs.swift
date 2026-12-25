import PersistenceCore
// Blueprint: | `BotRunOnceArgs.swift` | Declared arguments for `BotRunOnceArgs` |

struct BotRunOnceArgs: StandingBotArgs {
    static let idField = BotDeleteArgs.idField
    static let questionField = DoorFieldDescriptor("question", ToolSchema.nullable(ToolSchema.strSchema("Question or context for this run only.")), required: false)
    static let doorFields = [idField, questionField]

    let id: String
    let question: String?

    init(id: String) {
        self.id = id
        question = nil
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.thingID(Self.idField) ?? ""
        question = try door.string(Self.questionField)
    }
}
