import SenseCore
// Blueprint: | `StudioStanceFields.swift` | Declared arguments for `StudioStanceFields` |

struct StudioStanceFields: DoorObjectSchema {
    static let kindField = DoorFieldDescriptor.suggestedString("kind", StudioStance.argumentValues, """
        Choose \(StudioStance.argumentValues.joined(separator: ", ")), case-insensitive. Use \(StudioStance.open.rawValue) if still working on it, \
        \(StudioStance.formed.rawValue) if you know what you think, or \(StudioStance.abstained.rawValue) if you chose to abstain.
        """, required: true)
    static let reasonField = DoorFieldDescriptor.string("reason", "Optional — why you abstained, or what is still open.")
    static let doorFields = NonEmptyFields(kindField, reasonField)

    let kind: String
    let reason: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)!
        reason = try door.string(Self.reasonField)
    }
}
