import PersistenceCore
// Blueprint: | `DelegationStatusArgs.swift` | Declared arguments for `DelegationStatusArgs` |

struct DelegationStatusArgs: DoorArgs {
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Deliveries per page: default 8, max 12."), required: false)
    static let offsetField = DoorFieldDescriptor("offset", ToolSchema.intSchema("Delivery offset. Follow next_offset; omit on first page."), required: false)
    static let agentField = DoorFieldDescriptor.string("agent", """
        Optional saved contact whose jobs and deliveries to list, or self for my own lines. Omit for everything.
        """)
    static let detailField = DoorFieldDescriptor.string("detail", "Delivery compact (default) or full lifecycle metadata.")
    static let doorFields = [limitField, offsetField, agentField, detailField]

    let limit: Int?
    let offset: Int?
    let agent: String?
    let detail: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        limit = try door.int(Self.limitField)
        offset = try door.int(Self.offsetField)
        agent = try door.string(Self.agentField)
        detail = try door.string(Self.detailField)
    }
}
