// Blueprint: | `StudioConsultReadArgs.swift` | Declared arguments for `StudioConsultReadArgs` |

struct StudioConsultReadArgs: DoorArgs {
    static let consultIDField = DoorFieldDescriptor.string("consult_id", "The exact consult_id returned by studio.consult.", required: true)
    static let doorFields = [consultIDField]

    let consultID: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        consultID = try door.string(Self.consultIDField)!
    }
}
