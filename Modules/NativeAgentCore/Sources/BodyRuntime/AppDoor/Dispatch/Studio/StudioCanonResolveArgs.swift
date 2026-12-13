import PersistenceCore
// Blueprint: | `StudioCanonResolveArgs.swift` | Declared arguments for `StudioCanonResolveArgs` |

struct StudioCanonResolveArgs: DoorArgs {
    static let proposalIDField = DoorFieldDescriptor.string("proposal_id", "The proposal_id from studio.canon.", required: true)
    static let decisionField = DoorFieldDescriptor("decision", ToolSchema.enumStringSchema(["approve", "deny"], "Both record the decision; only approve changes canon."), required: true)
    static let standingField = DoorFieldDescriptor("standing", ToolSchema.enumStringSchema(["canon", "anti_canon"], """
        Which shelf, when approving a promote. Default canon. Nothing infers this from my writing — it is mine to say.
        """), required: false)
    static let noteField = DoorFieldDescriptor.string("note", "Optional line recorded on the row, in your own words.")
    static let doorFields = [proposalIDField, decisionField, standingField, noteField]

    let proposalID: String
    let decision: String
    let standing: String?
    let note: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        proposalID = try door.string(Self.proposalIDField)!
        decision = try door.string(Self.decisionField)!
        standing = try door.string(Self.standingField)
        note = try door.string(Self.noteField)
    }
}
