// Blueprint: | `StudioReceptionFields.swift` | Declared arguments for `StudioReceptionFields` |

struct StudioReceptionFields: DoorObjectSchema {
    static let howField = DoorFieldDescriptor.string("how", "Original, reproduction, screening, playthrough, excerpt — or whatever it actually was.")
    static let wholeOrPartField = DoorFieldDescriptor.string("whole_or_part", "The whole thing, or which part.")
    static let doorFields = NonEmptyFields(howField, wholeOrPartField)

    let how: String?
    let wholeOrPart: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        how = try door.string(Self.howField)
        wholeOrPart = try door.string(Self.wholeOrPartField)
    }
}
