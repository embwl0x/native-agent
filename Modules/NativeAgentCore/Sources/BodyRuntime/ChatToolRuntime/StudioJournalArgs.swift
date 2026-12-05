import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `StudioJournalArgs.swift` | Declared arguments for `StudioJournalArgs` |

struct StudioJournalArgs: DoorArgs {
    static func isTransportMetadata(_ key: String) -> Bool { ["__session_id", "session_id", "sessionId"].contains(key) }
    static let encounteredAtField = DoorFieldDescriptor.string("encountered_at", """
        When you actually encountered it, as a local date word or ISO-8601 timestamp. Omit to use now. The server stamps recorded_at separately.
        """, format: "date-time")
    static let workField = DoorFieldDescriptor.object("work", StudioWorkFields.self, description: "What you encountered. Only title is required; fill the rest only with what you actually know.", required: true)
    static let receptionField = DoorFieldDescriptor.object("reception", StudioReceptionFields.self, description: "How you received it — this is what makes the encounter honest.", declaresRequired: false)
    static let artifactRefsField = DoorFieldDescriptor("artifact_refs", ActionDescriptor.stringOrStringArraySchema("What you actually saw / heard / read / played — paths or URLs."), required: false)
    static let originField = DoorFieldDescriptor.object("origin", StudioOriginFields.self, description: "Where this encounter came from. ref is required when kind=consult.", required: true)
    static let responseField = DoorFieldDescriptor.string("response", """
        The judgment, in your own words, at whatever length it takes. Required unless stance.kind=abstained.
        """)
    static let stanceField = DoorFieldDescriptor.object("stance", StudioStanceFields.self, description: "Where the judgment stands. abstained is a real outcome, not a failure.", required: true)
    static let relationsField = DoorFieldDescriptor.objects("relations", StudioRelationFields.self, description: "Typed links to earlier entries; the earlier entry is never rewritten.")
    static let tagsField = DoorFieldDescriptor("tags", ActionDescriptor.stringOrStringArraySchema("The tags, if you want them. Nothing tags an entry for you."), required: false)
    static let doorFields = [
        encounteredAtField, workField, receptionField, artifactRefsField,
        originField, responseField, stanceField, relationsField, tagsField
    ]
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]

    let encounteredAt: String?
    let work: StudioWorkFields
    let reception: StudioReceptionFields?
    let artifactRefs: [String]?
    let origin: StudioOriginFields
    let response: String?
    let stance: StudioStanceFields
    let relations: [StudioRelationFields]?
    let tags: [String]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        encounteredAt = try door.string(Self.encounteredAtField)
        work = try door.object(Self.workField, as: StudioWorkFields.self)!
        reception = try door.object(Self.receptionField, as: StudioReceptionFields.self)
        artifactRefs = try door.stringOrList(Self.artifactRefsField)?.values
        origin = try door.object(Self.originField, as: StudioOriginFields.self)!
        response = try door.string(Self.responseField)
        stance = try door.object(Self.stanceField, as: StudioStanceFields.self)!
        relations = try door.objects(Self.relationsField, as: StudioRelationFields.self)
        tags = try door.stringOrList(Self.tagsField)?.values
    }
}
