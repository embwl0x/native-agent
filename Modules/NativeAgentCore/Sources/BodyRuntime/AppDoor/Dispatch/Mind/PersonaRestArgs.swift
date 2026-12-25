import DeskCore
import NativeAgentShared
import MacNerves
// Blueprint: | `PersonaRestArgs.swift` | Declared arguments for `PersonaRestArgs` |

struct PersonaRestArgs: DoorArgs {
    static let kindField = DoorFieldDescriptor.thing("kind", SelfDocument.self,
        "One of: \(PersonaEngine.personaWriteKinds.joined(separator: ", ")). USER reads pins and is read-only.", required: true)
    static let passageField = DoorFieldDescriptor.string("passage",
        "The paragraph, or consecutive paragraphs, to rest, exactly as the document holds them.", required: true)
    static let becauseField = DoorFieldDescriptor.string("because", "One line saying why it rests.", required: true)
    static let doorFields: [DoorFieldDescriptor] = [kindField, passageField, becauseField]
    let kind: ThingGiven
    let passage: String
    let because: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.requiredThing(Self.kindField)
        passage = try door.requiredString(Self.passageField)
        because = try door.requiredString(Self.becauseField)
    }
}
