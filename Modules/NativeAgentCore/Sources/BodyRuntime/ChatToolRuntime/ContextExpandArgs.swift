import PersistenceCore
// Blueprint: | `ContextExpandArgs.swift` | Address an exact context item |

struct ContextExpandArgs: DoorArgs {
    static let argumentReferences: [String: AppAction.ArgumentReference] = [
        "message_id": .init(parameter: "atom_id", prefix: "history:", qualifiers: ["agent"]),
        "history": .init(parameter: "atom_id", prefix: "history:", qualifiers: ["agent"]),
    ]
    static let atomIDField = DoorFieldDescriptor.string("atom_id",
        "Offered atom id, history:<message id>, body:<joint>, memory:<id>, a retained result:<handle>, or kg:<entity id>.",
        required: true)
    static let maxCharactersField = DoorFieldDescriptor.int("max_characters",
        "Optional bounded character limit for offered atoms, history:, and memory: (not result: or kg:).")
    static let offsetField = DoorFieldDescriptor.int("offset",
        "Optional character offset (default 0) for offered atoms, history:, and memory:; continue with next_offset until null.")
    static let pageField = DoorFieldDescriptor.int("page",
        "Optional 0-based section page (default 0) for result: handles only; continue with next_page until null.")
    static let doorFields: [DoorFieldDescriptor] = [atomIDField, maxCharactersField, offsetField, pageField]
    let atomID: String
    let maxCharacters: Int?
    let offset: DoorNumberLiteral?
    let page: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        atomID = try door.requiredString(Self.atomIDField)
        maxCharacters = try door.numberLiteral(Self.maxCharactersField)?.wire.exactIntegerValue
        offset = try door.numberLiteral(Self.offsetField)
        page = try door.numberLiteral(Self.pageField)
    }
}
