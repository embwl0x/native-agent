import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `DeskAddItemArgs.swift` | Declared arguments for `DeskAddItemArgs` |

struct DeskAddItemArgs: DoorArgs {
    static let kinds = DeskKind.allCases.map(\.rawValue)
    static let kindField = DoorFieldDescriptor.choice("kind", kinds,
        "Optional item kind: \(kinds.joined(separator: " | ")); left out, \(DeskItem.tasksKind.rawValue), as a user's task.")
    static let projectField = DoorFieldDescriptor.string("project", "Desk bucket. Defaults to the parent's or \(DeskItem.tasksProject).")
    static let placeField = DoorFieldDescriptor.string("place", "Known folder by unique project name instead of project. Requires trusted Full Mac.")
    static let noteField = DoorFieldDescriptor.string("note", "Save with new or matching work. An identical last note by me stays once.")
    static let titleField = DoorFieldDescriptor.string("title", "Short item title.", required: true)
    static let untilField = DoorFieldDescriptor.string("until", """
        Optional date to defer the item in this add call: today, tomorrow, yesterday, this week, next week, yyyy-MM-dd or an ISO timestamp.
        """, format: "date")
    static let deferredField = DoorFieldDescriptor.string("defer", "Alias for until; if both are supplied, they must agree.", format: "date")
    static let parentField = DoorFieldDescriptor.thing("parent", DeskEntry.self, "Optional parent item handle to nest this item under.")
    static let summaryField = DoorFieldDescriptor.string("summary", """
        Optional one-line summary. Desk has no priority field; offer a searchable tag here, then use desk.read query to find it.
        """)
    static let assigneeField = DoorFieldDescriptor.string("assignee", "Optional freeform delegation assignee, such as the coding agent.")
    static let laneOfField = DoorFieldDescriptor.thing("lane_of", DeskEntry.self, """
        Optional coordinating Desk item handle (or visible alias) for this delegated task. This link does not change Desk \
        hierarchy.
        """)
    static let allowDuplicateField = DoorFieldDescriptor("allow_duplicate", ToolSchema.boolSchema("""
        Explicitly create a second equivalent live item instead of reusing the existing owner. Default false.
        """), required: false)
    static let doorFields = [
        kindField, projectField, placeField, titleField, noteField, untilField, deferredField, parentField,
        summaryField, assigneeField, laneOfField, allowDuplicateField
    ]

    let kind: String?
    let project: String?
    let place: String?
    let note: String?
    let title: String
    let until: String?
    let deferred: String?
    let parent: String?
    let summary: String?
    let assignee: String?
    let laneOf: String?
    let allowDuplicate: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        kind = try door.string(Self.kindField)
        project = try door.string(Self.projectField)
        place = try door.string(Self.placeField)
        note = try door.string(Self.noteField)
        title = try door.string(Self.titleField)!
        until = try door.string(Self.untilField)
        deferred = try door.string(Self.deferredField)
        parent = try door.thingID(Self.parentField)
        summary = try door.string(Self.summaryField)
        assignee = try door.string(Self.assigneeField)
        laneOf = try door.thingID(Self.laneOfField)
        allowDuplicate = try door.bool(Self.allowDuplicateField)
    }
}
