import PersistenceCore
import DeskCore
// Blueprint: | `DeskCloseArgs.swift` | Declared arguments for `DeskCloseArgs` |

struct DeskCloseArgs: DoorArgs {
    static let reasonField = DoorFieldDescriptor.string("reason", "Why it closes: the outcome, or the user's instruction; the same word queue.done takes.", required: true)
    static let canceledField = DoorFieldDescriptor("canceled", ToolSchema.boolSchema("""
        Request cancellation. A retained result from a delivered once-habit on the unchanged step can set done. Default false.
        """), required: false)
    static let subtreeField = DoorFieldDescriptor("subtree", ToolSchema.boolSchema("Also close every open descendant in this call. Returns closed count + handles. Default false."), required: false)
    static let expectedUpdatedAtField = DoorFieldDescriptor("expected_updated_at", ToolSchema.versionSchema("""
        Optional row version from a just-read Desk projection. When supplied, refuses if the item changed before this close.
        """), required: false)
    static let doorFields = [DeskUpdateItemArgs.handleField, reasonField, canceledField, subtreeField, expectedUpdatedAtField]
    static let argumentNames = ["reason": ["evidence", "summary"], "canceled": ["status"]]

    let handle: String
    let reason: String
    let canceled: Bool?
    let subtree: Bool?
    let expectedUpdatedAt: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.string(DeskUpdateItemArgs.handleField)!
        reason = try door.string(Self.reasonField)!
        canceled = try door.bool(Self.canceledField)
        subtree = try door.bool(Self.subtreeField)
        expectedUpdatedAt = try door.string(Self.expectedUpdatedAtField)
    }
}
