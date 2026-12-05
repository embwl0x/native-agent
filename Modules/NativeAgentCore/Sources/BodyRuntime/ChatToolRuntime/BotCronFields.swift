// Blueprint: | `BotCronFields.swift` | Declared arguments for `BotCronFields` |

struct BotCronFields: DoorObjectSchema {
    static let expressionField = DoorFieldDescriptor.string("expression", required: true)
    static let doorFields = NonEmptyFields(expressionField)
    let expression: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        expression = try door.string(Self.expressionField)!
    }
}
