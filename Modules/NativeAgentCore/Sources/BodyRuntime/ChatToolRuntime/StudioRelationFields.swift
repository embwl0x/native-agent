// Blueprint: | `StudioRelationFields.swift` | Declared arguments for `StudioRelationFields` |

struct StudioRelationFields: DoorObjectSchema {
    static let kindField = DoorFieldDescriptor.string("kind", "deepens|contradicts|revises|echoes", required: true)
    static let entryIDField = DoorFieldDescriptor.string("entry_id", required: true)
    static let doorFields = NonEmptyFields(kindField, entryIDField)

    let kind: String
    let entryID: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)!
        entryID = try door.string(Self.entryIDField)!
    }
}
