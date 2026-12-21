// Blueprint: | `GetPersonaDocArgs.swift` | Declared arguments for `GetPersonaDocArgs` |

struct GetPersonaDocArgs: DoorArgs {
    static let docField = DoorFieldDescriptor.string("doc", "One of: SOUL, USER, AGENTS, VOICE, GROWTH, MEMORY, or surface:<surface> for its guidance")
    static let kindField = DoorFieldDescriptor.string("kind", "Same as doc; accepted so it matches persona.read.")
    static let doorFields: [DoorFieldDescriptor] = [docField, kindField]
    let doc: String?
    let kind: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        doc = try door.string(Self.docField)
        kind = try door.string(Self.kindField)
    }
}
