import SenseCore
// Blueprint: | `StudioShelfSetArgs.swift` | Declared arguments for `StudioShelfSetArgs` |

struct StudioShelfSetArgs: DoorArgs {
    static func isTransportMetadata(_ key: String) -> Bool { key == "__session_id" }
    static let slotsField = DoorFieldDescriptor.objects("slots", StudioShelfSlotFields.self, maxItems: StudioWorkingShelf.capacity, required: true)
    static let doorFields = [slotsField]

    let slots: [StudioShelfSlotFields]

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        slots = try door.objects(Self.slotsField, as: StudioShelfSlotFields.self)!
    }
}
