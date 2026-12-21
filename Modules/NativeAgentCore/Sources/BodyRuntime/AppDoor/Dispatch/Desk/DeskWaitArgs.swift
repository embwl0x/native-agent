import PersistenceCore
import DeskCore
// Blueprint: | `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |

struct DeskWaitArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.string("handle", "The item's handle or visible Desk number.", required: true, subject: true)
    static let onField = DoorFieldDescriptor("on", ToolSchema.obj([
            ("anyOf", .array([
                ToolSchema.strSchema("agent for my own time, owner for a user answer, another name or description to hold, or a Desk/experience id to return on settlement."),
                ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.strSchema("An observed Desk/experience id.")), ("minItems",
                    .int(1))]),
                AppActions.causeSchema,
            ])),
        ]), required: true)
    static let noteField = DoorFieldDescriptor.string("note", "Optional explanation saved with the wait.")
    static let doorFields = [handleField, onField, noteField]

    let handle: String
    let on: DoorStringOrList?
    let cause: DeskStep.CausalWait.Trigger?
    let note: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(Self.handleField)!
        let raw = try door.value(Self.onField)!
        switch raw {
        case .object:
            guard let trigger = DeskStep.CausalWait.Trigger(declared: raw) else {
                throw DoorDecodeError(path: door.path + ".on",
                                      accepted: "one cause: {at:<ISO 8601 instant>}, {happening:{kind:<kind>,subject:<exact subject>}} or {desk:<id>}; "
                                          + "a wait in your own words is on:\"<words>\", a plain string")
            }
            on = nil
            cause = trigger
        case .string(let text):
            on = .string(text)
            cause = nil
        default:
            let words = raw.arrayValue?.compactMap(\.stringValue) ?? []
            guard words.count == raw.arrayValue?.count else {
                throw DoorDecodeError(path: door.path + ".on", accepted: "a string, a list of strings, or one cause")
            }
            on = .list(words)
            cause = nil
        }
        note = try door.string(Self.noteField)
    }
}
