import PersistenceCore
// Blueprint: | `BotBudgetFields.swift` | Declared arguments for `BotBudgetFields` |

struct BotBudgetFields: DoorObjectSchema {
    static let tokensField = DoorFieldDescriptor("tokens", ToolSchema.intSchema("Whole-turn output token allowance; measured conservatively across requests.", minimum: 1), required: true)
    static let doorFields = NonEmptyFields(tokensField)
    let value: BotBudget

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        value = BotBudget(tokens: try door.int(Self.tokensField)!)
    }
}
