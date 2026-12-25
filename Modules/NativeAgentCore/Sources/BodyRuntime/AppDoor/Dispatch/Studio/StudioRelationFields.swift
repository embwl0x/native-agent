import PersistenceCore
import SenseCore
// Blueprint: | `StudioRelationFields.swift` | Declared arguments for `StudioRelationFields` |

struct StudioRelationFields: DoorObjectSchema {
    static let kindField = DoorFieldDescriptor("kind", ToolSchema.enumStringSchema(StudioRelationKind.argumentValues), required: true)
    static let entryIDField = DoorFieldDescriptor.thing("entry_id", JournalEntry.self, required: true)
    static let doorFields = NonEmptyFields(kindField, entryIDField)

    let kind: String
    let entryID: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)!
        entryID = try door.thingID(Self.entryIDField) ?? ""
    }
}
