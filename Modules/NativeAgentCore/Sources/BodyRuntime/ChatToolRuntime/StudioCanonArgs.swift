import PersistenceCore
// Blueprint: | `StudioCanonArgs.swift` | Declared arguments for `StudioCanonArgs` |

struct StudioCanonArgs: DoorArgs {
    static let includeProposalsField = DoorFieldDescriptor("include_proposals", ToolSchema.nullable(ToolSchema.boolSchema("Include the proposals waiting on the agent. Default true.")), required: false)
    static let doorFields = [includeProposalsField]

    let includeProposals: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        includeProposals = try door.bool(Self.includeProposalsField)
    }
}
