// Blueprint: | `BotLearnArgs.swift` | Helper learning action with the note length it asks for |

struct BotLearnArgs: StandingBotArgs {
    static let textField = DoorFieldDescriptor.string("text", """
        A lesson for your next run in up to \(BotDefinition.noteBound) characters, such as a source, preference or method.
        """, required: true)
    static let doorFields = [textField]

    let text: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        text = try door.string(Self.textField)!
    }
}
