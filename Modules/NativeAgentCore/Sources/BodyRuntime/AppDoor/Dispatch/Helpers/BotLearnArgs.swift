// Blueprint: | `BotLearnArgs.swift` | Declared arguments for `BotLearnArgs` |

struct BotLearnArgs: StandingBotArgs {
    static let textField = DoorFieldDescriptor.string("text", """
        What you learned doing this work that would make your next run better, in a sentence or two: where the answer was, what the user \
        did not want, a method that worked.
        """, required: true)
    static let doorFields = [textField]

    let text: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        text = try door.string(Self.textField)!
    }
}
