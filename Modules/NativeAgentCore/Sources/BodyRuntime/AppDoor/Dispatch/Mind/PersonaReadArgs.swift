import DeskCore
// Blueprint: | `PersonaReadArgs.swift` | Declared arguments for `PersonaReadArgs` |

struct PersonaReadArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.thing("kind", SelfDocument.self,
        "One of: \(PersonaEngine.personaReadKinds.joined(separator: ", ")).", required: true)
    static let doorFields: [DoorFieldDescriptor] = [kindField]
    let kind: ThingGiven

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredThing(Self.kindField)
    }
}
