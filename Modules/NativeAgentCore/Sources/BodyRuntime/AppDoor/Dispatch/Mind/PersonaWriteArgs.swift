import DeskCore
import PersistenceCore
// Blueprint: | `PersonaWriteArgs.swift` | Declared arguments for `PersonaWriteArgs` |

struct PersonaWriteArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.thing("kind", SelfDocument.self,
        "One of: \(PersonaEngine.personaWriteKinds.joined(separator: ", ")). USER reads pins and is read-only.", required: true)
    static let contentField = DoorFieldDescriptor.string("content", "Full replacement document content.", required: true)
    static let retireField = DoorFieldDescriptor.openObject("retire", reason: "Each retired line names its reason.", description: """
                growth only: each REM-approved line this rewrite drops, exactly as written, mapped to why it goes. A retired line \
                is not offered again.
                """, values: .typed(ToolSchema.strSchema()))
    static let doorFields: [DoorFieldDescriptor] = [kindField, contentField, retireField]
    let kind: ThingGiven
    let content: String
    let retire: [String: String]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredThing(Self.kindField)
        content = try door.requiredString(Self.contentField)
        retire = try door.stringMap(Self.retireField)
    }
}
