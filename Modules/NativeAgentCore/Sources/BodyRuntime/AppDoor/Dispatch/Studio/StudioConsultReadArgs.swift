import SenseCore
// Blueprint: | `StudioConsultReadArgs.swift` | Declared arguments for `StudioConsultReadArgs` |

struct StudioConsultReadArgs: DoorArgs {
    static let consultIDField = DoorFieldDescriptor.thing("consult_id", ConsultEntry.self, "The consult, or its id.", required: true)
    static let doorFields = [consultIDField]

    let consultID: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        consultID = try door.thingID(Self.consultIDField) ?? ""
    }
}
