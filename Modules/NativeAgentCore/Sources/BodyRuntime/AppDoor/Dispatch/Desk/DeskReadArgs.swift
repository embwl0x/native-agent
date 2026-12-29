import PersistenceCore
import MindCore
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `DeskReadArgs.swift` | Declared arguments for `DeskReadArgs` |

struct DeskReadArgs: DoorArgs {
    static let includeArchivedField = DoorFieldDescriptor("include_archived", ToolSchema.boolSchema("""
        Also page archived items matching the same handle or query, with their own total/has_more. Exact archived reads require \
        the stable handle. Default false.
        """), required: false)
    static let archivedOffsetField = DoorFieldDescriptor("archived_offset", ToolSchema.intSchema("""
        Archived row offset: copy from next_archive_read; initially uses offset. Archives have their own total/has_more in \
        archives.
        """), required: false)
    static let handleField = DoorFieldDescriptor.thing("handle", DeskEntry.self, """
        Exact live Desk handle or visible alias. Read the item in record, with children, notes and linked_evidence alongside. \
        Omit handle to list items. Mutually exclusive with query.
        """, subject: true)
    static let queryField = DoorFieldDescriptor.string("query", """
        Optional case-insensitive text search across the full live Desk, including notes and step words (query \"my queue\" \
        lists MY QUEUE). Mutually exclusive with handle; limit/offset page the matches.
        """)
    static let updatedOnField = DoorFieldDescriptor.string("updated_on", """
        Filter items updated within a local date word's day or week, or an exact YYYY-MM-DD. With include_archived, filters archives by \
        their closed date. Can combine with query.
        """)
    static let waitingOnUserField = DoorFieldDescriptor("waiting_on_user",
        ToolSchema.boolSchema("Filter the live list to recorded Desk and MY QUEUE waits on the user."), required: false)
    static let sortField = DoorFieldDescriptor("sort", ToolSchema.enumStringSchema(["recent", "stale"], """
        recent (default) or stale (oldest first). Changes order only; fields and matching items are unchanged.
        """), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Rows to give. A model's page is 1–100, default 25; a script gets every row, or as many as limit says."), required: false)
    static let offsetField = DoorFieldDescriptor("offset", ToolSchema.intSchema("Row offset, default zero. Copy next_read for continuation."), required: false)
    static let notesOffsetField = DoorFieldDescriptor("notes_offset", ToolSchema.intSchema("Structured selected-record continuation: note offset; omit initially."), required: false)
    static let refsOffsetField = DoorFieldDescriptor("refs_offset", ToolSchema.intSchema("Structured selected-record continuation: linked-evidence offset; omit initially."), required: false)
    static let detailOffsetField = DoorFieldDescriptor("detail_offset", ToolSchema.intSchema("""
        Read a bounded window of the complete selected record, including full notes. Omit for the selectable overview; start at \
        zero.
        """), required: false)
    static let detailVersionField = DoorFieldDescriptor("detail_version", ToolSchema.versionSchema("""
        Exact complete-record version returned by the owner. Required for a nonzero detail_offset; changed records must restart.
        """), required: false)
    static let whatIfField = DoorFieldDescriptor("what_if", .object([:]), required: false)
    static let doorFields = [
        whatIfField,
        includeArchivedField, archivedOffsetField, handleField, queryField,
        updatedOnField, waitingOnUserField, sortField, limitField, offsetField, notesOffsetField,
        refsOffsetField, detailOffsetField, detailVersionField
    ]

    let whatIf: JSONValue?
    let includeArchived: Bool?
    let archivedOffset: Int?
    let handle: String?
    let query: String?
    let updatedOn: String?
    let waitingOnUser: Bool?
    let sort: String?
    let limit: Int?
    let offset: Int?
    let notesOffset: Int?
    let refsOffset: Int?
    let detailOffset: Int?
    let detailVersion: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        whatIf = try door.value(Self.whatIfField)
        includeArchived = try door.bool(Self.includeArchivedField)
        archivedOffset = try door.int(Self.archivedOffsetField)
        handle = try door.thingID(Self.handleField)
        query = try door.string(Self.queryField)
        updatedOn = try door.string(Self.updatedOnField)
        waitingOnUser = try door.bool(Self.waitingOnUserField)
        sort = try door.string(Self.sortField)
        limit = try door.int(Self.limitField)
        offset = try door.int(Self.offsetField)
        notesOffset = try door.int(Self.notesOffsetField)
        refsOffset = try door.int(Self.refsOffsetField)
        detailOffset = try door.int(Self.detailOffsetField)
        detailVersion = try door.string(Self.detailVersionField)
    }
}
