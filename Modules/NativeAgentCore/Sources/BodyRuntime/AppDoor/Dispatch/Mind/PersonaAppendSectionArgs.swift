import DeskCore
import NativeAgentShared
import MacNerves
// Blueprint: | `PersonaAppendSectionArgs.swift` | Declared arguments for `PersonaAppendSectionArgs` |

struct PersonaAppendSectionArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.string("kind",
        "One of: \(PersonaEngine.personaWriteKinds.joined(separator: ", ")). USER.md is generated from Memories.", required: true)
    static let titleField = DoorFieldDescriptor.string("title", "Markdown section title. Do not include the leading ##.", required: true)
    static let contentField = DoorFieldDescriptor.string("content", "Section body to append.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [kindField, titleField, contentField]
    let kind: String
    let title: String
    let content: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredString(Self.kindField)
        title = try door.requiredString(Self.titleField)
        content = try door.requiredString(Self.contentField)
    }
}
