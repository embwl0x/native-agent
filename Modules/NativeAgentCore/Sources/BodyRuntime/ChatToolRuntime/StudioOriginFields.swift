// Blueprint: | `StudioOriginFields.swift` | Declared arguments for `StudioOriginFields` |

struct StudioOriginFields: DoorObjectSchema {
    static let kindField = DoorFieldDescriptor.string("kind", """
        wandering (you went looking), consult (it came in through studio.consult), project (it came out of work); \
        case-insensitive.
        """, required: true)
    static let refField = DoorFieldDescriptor.string("ref", "The consult_id when kind=consult; otherwise whatever identifies the source.")
    static let doorFields = NonEmptyFields(kindField, refField)

    let kind: String
    let ref: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)!
        ref = try door.string(Self.refField)
    }
}
