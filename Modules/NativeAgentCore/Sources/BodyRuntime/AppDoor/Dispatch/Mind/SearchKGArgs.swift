// Blueprint: | `SearchKGArgs.swift` | Declared arguments for `SearchKGArgs` |

struct SearchKGArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Text to search for. Omit for the graph overview, filtered browsing, or an exact entity_id read.")
    static let limitField = DoorFieldDescriptor.int("limit", "max results, default 10, at most 100; with entity_id, the most edges listed", minimum: 1,
        maximum: 100)
    static let typeField = DoorFieldDescriptor.string("type", """
        Optional: only entities of these types, comma-separated: person, organization, project, concept, place, event, tool, \
        fact.
        """)
    static let sinceField = DoorFieldDescriptor.choice("since", ["day", "week", "month"], "Optional: only entities seen in the last day, week or month.")
    static let entityIDField = DoorFieldDescriptor.string("entity_id", "Optional: an entity id from a search result. Returns that entity, its edges and its neighbors.")
    static let doorFields: [DoorFieldDescriptor] = [queryField, limitField, typeField, sinceField, entityIDField]
    let query: String?
    let limit: Int?
    let type: String?
    let since: String?
    let entityID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        limit = try door.int(Self.limitField)
        type = try door.string(Self.typeField)
        since = try door.string(Self.sinceField)
        entityID = try door.string(Self.entityIDField)
    }
}
