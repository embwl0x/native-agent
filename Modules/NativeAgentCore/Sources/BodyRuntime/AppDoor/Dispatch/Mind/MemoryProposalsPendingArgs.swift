// Blueprint: | `MemoryProposalsPendingArgs.swift` | Declared arguments for `MemoryProposalsPendingArgs` |

struct MemoryProposalsPendingArgs: DoorArgs {
    typealias Status = ToolDispatcher.ProposalListStatus
    static let statusField = DoorFieldDescriptor.choice("status", Status.allCases.map(\.rawValue),
        "pending (default) waits on the agent; rejected is the history of what was let go.")
    static let limitField = DoorFieldDescriptor.int("limit", "Rows, default 10, at most 50.", minimum: 1, maximum: 50)
    static let doorFields: [DoorFieldDescriptor] = [statusField, limitField]
    let status: Status
    let limit: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        let raw = try door.string(Self.statusField) ?? Status.pending.rawValue
        guard let value = Status(rawValue: raw) else {
            throw DoorDecodeError(path: door.path + ".status", accepted: Status.allCases.map(\.rawValue).joined(separator: " or "))
        }
        status = value
        limit = try door.int(Self.limitField)
    }
}
