// Blueprint: | `PersonaReadArgs.swift` | Declared arguments for `PersonaReadArgs` |

struct PersonaReadArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.suggestedString("kind", ["soul", "user", "voice", "growth", "agents"], "One of: soul, user, voice, growth, agents.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [kindField]
    let kind: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredString(Self.kindField)
    }
}
