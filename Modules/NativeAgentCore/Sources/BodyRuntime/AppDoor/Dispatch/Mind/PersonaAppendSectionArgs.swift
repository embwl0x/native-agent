import DeskCore
import NativeAgentShared
import MacNerves
// Blueprint: | `PersonaAppendSectionArgs.swift` | Declared arguments for `PersonaAppendSectionArgs` |

struct PersonaAppendSectionArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.thing("kind", SelfDocument.self,
        "One of: \(PersonaEngine.personaWriteKinds.joined(separator: ", ")). USER reads pins and is read-only.", required: true)
    static let titleField = DoorFieldDescriptor.string("title", "Markdown section title. Do not include the leading ##.", required: true)
    static let contentField = DoorFieldDescriptor.string("content", "Section body to append.", required: true)
    static let fromField = DoorFieldDescriptor.things("from", MemoryEntry.self,
        "Optional memories this section takes into mind; they stop being recalled because you now hold what they said.")
    static let doorFields: [DoorFieldDescriptor] = [kindField, titleField, contentField, fromField]
    let kind: ThingGiven
    let title: String
    let content: String
    let from: [ThingGiven]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredThing(Self.kindField)
        title = try door.requiredString(Self.titleField)
        content = try door.requiredString(Self.contentField)
        from = try door.things(Self.fromField)
    }
}
