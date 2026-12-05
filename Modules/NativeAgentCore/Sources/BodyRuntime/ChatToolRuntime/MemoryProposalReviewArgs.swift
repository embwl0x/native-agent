// Blueprint: | `MemoryProposalReviewArgs.swift` | Declared arguments for `MemoryProposalReviewArgs` |

struct MemoryProposalReviewArgs: DoorArgs {
    static let idField = DoorFieldDescriptor.string("id", "The proposal id from memory.proposals.", required: true)
    static let decisionField = DoorFieldDescriptor.choice("decision", ["accept", "reject"], "accept remembers it; reject drops it for good.", required: true)
    static let reasonField = DoorFieldDescriptor.string("reason", "Optional line recorded on a rejection, in your own words.")
    static let doorFields: [DoorFieldDescriptor] = [idField, decisionField, reasonField]
    let id: String
    let decision: String
    let reason: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
        decision = try door.string(Self.decisionField)!
        reason = try door.string(Self.reasonField)
    }
}
