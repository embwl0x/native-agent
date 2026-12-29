import PersistenceCore
// Blueprint: | `DelegationStatusArgs.swift` | Declared arguments for `DelegationStatusArgs` |

struct DelegationStatusArgs: DoorArgs {
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Rows per list, default 8, max 12."), required: false)
    static let offsetField = DoorFieldDescriptor("offset", ToolSchema.intSchema("Follow next_offset."), required: false)
    static let agentField = DoorFieldDescriptor.thing("agent", AgentContactEntry.self, """
        One contact or self. Omit for all.
        """)
    static let projectField = DoorFieldDescriptor.string("project", "Project name or path for now.")
    static let detailField = DoorFieldDescriptor.string("detail", "now for asks, compact or full to add judged jobs and settled replies, or a job ID. Left out: jobs open or not yet judged, and replies still owed or unconfirmed.")
    static let doorFields = [limitField, offsetField, agentField, detailField, projectField]

    let limit: Int?
    let offset: Int?
    let agent: String?
    let detail: String?
    let project: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        limit = try door.int(Self.limitField)
        offset = try door.int(Self.offsetField)
        agent = try door.thingID(Self.agentField)
        detail = try door.string(Self.detailField)
        project = try door.string(Self.projectField)
    }
}
