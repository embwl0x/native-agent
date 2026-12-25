// Blueprint: | `GetPersonaDocArgs.swift` | Declared arguments for `GetPersonaDocArgs` |

struct GetPersonaDocArgs: DoorArgs {
    static let docField = DoorFieldDescriptor.thing("doc", SelfDocument.self, "One of: SOUL, USER, AGENTS, VOICE, GROWTH, MEMORY, or surface:<surface> for its guidance")
    static let kindField = DoorFieldDescriptor.thing("kind", SelfDocument.self, "Same as doc; accepted so it matches persona.read.")
    static let doorFields: [DoorFieldDescriptor] = [docField, kindField]
    let doc: ThingGiven?
    let kind: ThingGiven?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        doc = try door.thing(Self.docField)
        kind = try door.thing(Self.kindField)
    }
}
