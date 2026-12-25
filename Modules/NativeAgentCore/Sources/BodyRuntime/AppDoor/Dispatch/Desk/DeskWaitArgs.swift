import PersistenceCore
import DeskCore
// Blueprint: | `DeskWaitArgs.swift` | Declared arguments for `DeskWaitArgs` |

struct DeskWaitArgs: DoorArgs {
    static let handleField = DoorFieldDescriptor.thing("handle", DeskEntry.self, "The item's handle or visible Desk number.", required: true, subject: true)
    static let onField = DoorFieldDescriptor("on", ToolSchema.obj([
            ("anyOf", .array([
                ToolSchema.strSchema("agent, owner, contact, conversation or Desk/experience id."),
                ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.strSchema("An observed Desk/experience id.")), ("minItems",
                    .int(1))]),
                AppActions.causeSchema,
            ])),
        ]), required: true)
    static let noteField = DoorFieldDescriptor.string("note", "Optional explanation saved with the wait.")
    static let doorFields = [handleField, onField, noteField]

    let handle: String
    let on: DoorStringOrList?
    let source: DeskStep.SourceTime.Request?
    let cause: DeskStep.CausalWait.Trigger?
    let note: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(Self.handleField)!
        let raw = try door.value(Self.onField)!
        source = DeskStep.SourceTime.Request(raw)
        switch raw {
        case .object where source != nil:
            on = nil
            cause = nil
        case .object:
            guard let trigger = DeskStep.CausalWait.Trigger(declared: raw) else {
                if let misfit = DeskStep.CausalWait.Trigger.misfit(raw) {
                    throw DoorDecodeError(path: door.path + ".on." + misfit.field, accepted: misfit.takes)
                }
                throw DoorDecodeError(path: door.path + ".on", accepted: "one cause: " + DeskStep.CausalWait.Trigger.forms)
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
