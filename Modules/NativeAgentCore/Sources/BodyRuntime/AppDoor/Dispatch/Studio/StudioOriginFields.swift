import SenseCore
// Blueprint: | `StudioOriginFields.swift` | Declared arguments for `StudioOriginFields` |

struct StudioOriginFields: DoorObjectSchema {
    static let kindField = DoorFieldDescriptor.suggestedString("kind", StudioOriginKind.argumentValues, """
        Choose \(StudioOriginKind.argumentValues.joined(separator: ", ")), case-insensitive. Use \(StudioOriginKind.wandering.rawValue) if you went \
        looking, \(StudioOriginKind.consult.rawValue) for studio.consult, or \(StudioOriginKind.project.rawValue) if it came out of work.
        """, required: true)
    static let refField = DoorFieldDescriptor.string("ref", "The consult's id when kind=consult; otherwise whatever identifies the source.")
    static let doorFields = NonEmptyFields(kindField, refField)

    let kind: String
    let ref: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)!
        ref = try door.string(Self.refField)
    }
}
