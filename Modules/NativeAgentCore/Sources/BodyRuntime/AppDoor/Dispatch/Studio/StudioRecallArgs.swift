import PersistenceCore
import SenseCore
// Blueprint: | `StudioRecallArgs.swift` | Declared arguments for `StudioRecallArgs` |

struct StudioRecallArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor("query", ToolSchema.nullable(ToolSchema.strSchema("""
        Free text matched across the entry's id, its work's title, creator and medium, the response, stance reason, reception, \
        tags, artifact refs and amendments; the work's date, edition and version are not searched. Omit, or send null, for no text filter.
        """)), required: false)
    static let titleField = DoorFieldDescriptor("title", ToolSchema.nullable(ToolSchema.strSchema("Substring of the work's title. Omit or null for no title filter.")), required: false)
    static let creatorField = DoorFieldDescriptor("creator", ToolSchema.nullable(ToolSchema.strSchema("Substring of the creator. Omit or null for no creator filter.")), required: false)
    static let mediumField = DoorFieldDescriptor("medium", ToolSchema.nullable(ToolSchema.strSchema("Substring of the medium. Omit or null for no medium filter.")), required: false)
    static let tagField = DoorFieldDescriptor("tag", ToolSchema.nullable(ToolSchema.strSchema("Exact tag (case-insensitive). Omit or null for no tag filter.")), required: false)
    static let relationKindField = DoorFieldDescriptor("relation_kind", ToolSchema.nullable(ToolSchema.enumStringSchema(StudioRelationKind.argumentValues,
        """
            Only entries carrying a relation of this kind. Every filter here is optional — send null (or omit this) unless you \
            truly want to restrict to related entries; entries with no relations are only findable without it.
            """)), required: false)
    static let relatedToField = DoorFieldDescriptor("related_to", ToolSchema.nullable(ToolSchema.strSchema("""
        Only entries whose relations point at this entry_id. Omit or null for no relation filter.
        """)), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.nullable(ToolSchema.intSchema("Entries to return: default 10, max 50. Omit or null for the default.",
        minimum: 1, maximum: 50)), required: false)
    static let doorFields = [
        queryField, titleField, creatorField, mediumField, tagField, relationKindField,
        relatedToField, limitField
    ]

    let query: String?
    let title: String?
    let creator: String?
    let medium: String?
    let tag: String?
    let relationKind: String?
    let relatedTo: String?
    let limit: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        title = try door.string(Self.titleField)
        creator = try door.string(Self.creatorField)
        medium = try door.string(Self.mediumField)
        tag = try door.string(Self.tagField)
        relationKind = try door.string(Self.relationKindField)
        relatedTo = try door.string(Self.relatedToField)
        limit = try door.int(Self.limitField)
    }
}
