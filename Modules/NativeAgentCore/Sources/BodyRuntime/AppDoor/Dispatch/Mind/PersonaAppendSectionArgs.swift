import DeskCore
import NativeAgentShared
import MacNerves
// Blueprint: | `PersonaAppendSectionArgs.swift` | Declared arguments for `PersonaAppendSectionArgs` |

struct PersonaAppendSectionArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.string("kind",
        "One of: \(PersonaEngine.personaWriteKinds.joined(separator: ", ")). USER is not yours to write: its generated part comes from pinned memories.", required: true)
    static let titleField = DoorFieldDescriptor.string("title", "Markdown section title. Do not include the leading ##.", required: true)
    static let contentField = DoorFieldDescriptor.string("content", "Section body to append.", required: true)
    static let fromField = DoorFieldDescriptor.strings("from",
        "Optional ids of memories this section takes into mind; they stop being recalled because you now hold what they said.")
    static let doorFields: [DoorFieldDescriptor] = [kindField, titleField, contentField, fromField]
    let kind: String
    let title: String
    let content: String
    let from: [String]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredString(Self.kindField)
        title = try door.requiredString(Self.titleField)
        content = try door.requiredString(Self.contentField)
        from = try door.strings(Self.fromField)
    }
}
