// Blueprint: | `MemoryProposalsPendingArgs.swift` | Declared arguments for `MemoryProposalsPendingArgs` |

struct MemoryProposalsPendingArgs: DoorArgs {
    static let statusField = DoorFieldDescriptor.choice("status", ["pending", "rejected"],
        "pending (default) waits on the agent; rejected is the history of what was let go.")
    static let limitField = DoorFieldDescriptor.int("limit", "Rows, default 10, at most 50.", minimum: 1, maximum: 50)
    static let doorFields: [DoorFieldDescriptor] = [statusField, limitField]
    let status: String?
    let limit: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        status = try door.string(Self.statusField)
        limit = try door.int(Self.limitField)
    }
}
