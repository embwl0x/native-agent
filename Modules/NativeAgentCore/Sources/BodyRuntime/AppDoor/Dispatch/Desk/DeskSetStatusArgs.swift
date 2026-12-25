import PersistenceCore
import NativeAgentShared
// Blueprint: | `DeskSetStatusArgs.swift` | Declared arguments for `DeskSetStatusArgs` |

struct DeskSetStatusArgs: DoorArgs {
    static let statuses = DeskStatus.allCases.map(\.rawValue)
    static let statusField = DoorFieldDescriptor.string("status", """
        New status: \(statuses.joined(separator: " | ")). To wait on anyone or anything, use desk.wait. blocked is for an item handed to \
        someone else or one that already has blockers.
        """, required: true)
    static let remainingWorkField = DoorFieldDescriptor("remaining_work", ToolSchema.nullable(ToolSchema.strSchema("""
        Optional exact remaining authorized work. Attach a durable continuation to this existing task before starting a \
        long job; settled calls and pending effects survive turn limits and restart. Never repeat an uncertain effect; \
        verify it through its domain first. Omit or send null when only tracking status.
        """)), required: false)
    static let blockedReasonField = DoorFieldDescriptor.string("blocked_reason", "Why it's blocked (when status=blocked).")
    static let reasonField = DoorFieldDescriptor.string("reason", "Alias for blocked_reason. If both are supplied, they must agree.")
    static let waitingOnField = DoorFieldDescriptor.string("waiting_on", "Who holds an item handed to someone else (when status=blocked). A wait of my own is desk.wait.")
    static let assigneeField = DoorFieldDescriptor("assignee", ToolSchema.nullable(ToolSchema.strSchema("Optional assignee update; omitted/null/blank preserves it. Cannot clear assignments.")), required: false)
    static let laneOfField = DoorFieldDescriptor("lane_of", ThingArgument.nullable(ThingArgument.schema(DeskEntry.self, """
        Optional live coordinating Desk handle/alias for this delegation. Omitted/null/blank preserves the link; cannot \
        clear it. Send null if unchanged; never the item's own handle.
        """)), required: false)
    static let progressField = DoorFieldDescriptor.object("progress", DeskProgressFields.self, description: "Optional explicit progress. Requires 0 <= done <= total and total > 0; omit or send null when unknown.").nullable()
    static let doorFields = [
        DeskUpdateItemArgs.handleField, statusField, remainingWorkField, blockedReasonField,
        reasonField, waitingOnField, assigneeField, laneOfField, progressField
    ]

    let handle: String
    let status: String
    let remainingWork: String?
    let blockedReason: String?
    let reason: String?
    let waitingOn: String?
    let assignee: String?
    let laneOf: String?
    let progress: DeskProgressFields?

    init(waiting handle: String, on name: String, note: String?) {
        self.handle = handle
        status = "waiting on " + name
        reason = note
        remainingWork = nil
        blockedReason = nil
        waitingOn = nil
        assignee = nil
        laneOf = nil
        progress = nil
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        handle = try door.thingID(DeskUpdateItemArgs.handleField)!
        status = try door.string(Self.statusField)!
        remainingWork = try door.string(Self.remainingWorkField)
        blockedReason = try door.string(Self.blockedReasonField)
        reason = try door.string(Self.reasonField)
        waitingOn = try door.string(Self.waitingOnField)
        assignee = try door.string(Self.assigneeField)
        laneOf = try door.thingID(Self.laneOfField)
        progress = try door.object(Self.progressField, as: DeskProgressFields.self)
    }
}
