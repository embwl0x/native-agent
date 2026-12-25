// Blueprint: | `MemoryProposalReviewArgs.swift` | Declared arguments for `MemoryProposalReviewArgs` |

struct MemoryProposalReviewArgs: DoorArgs {
    typealias Decision = ToolDispatcher.ProposalReviewDecision
    static let idField = DoorFieldDescriptor.thing("id", MemoryProposalEntry.self, "The proposal id from memory.proposals.", required: true)
    static let decisionField = DoorFieldDescriptor.choice("decision", Decision.allCases.map(\.rawValue),
        "accept remembers the proposal; reject lets the proposal go.", required: true)
    static let reasonField = DoorFieldDescriptor.string("reason", "Optional line recorded on a rejection, in your own words.")
    static let doorFields: [DoorFieldDescriptor] = [idField, decisionField, reasonField]
    let id: ThingGiven
    let decision: Decision
    let reason: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredThing(Self.idField)
        guard let value = Decision(rawValue: try door.requiredString(Self.decisionField)) else {
            throw DoorDecodeError(path: door.path + ".decision", accepted: Decision.allCases.map(\.rawValue).joined(separator: " or "))
        }
        decision = value
        reason = try door.string(Self.reasonField)
    }
}
