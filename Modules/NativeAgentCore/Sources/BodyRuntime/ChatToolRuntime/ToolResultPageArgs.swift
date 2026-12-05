import PersistenceCore
import MindCore
// Blueprint: | `ToolResultPageArgs.swift` | Declared arguments for `ToolResultPageArgs` |

struct ToolResultPageArgs: DoorArgs {
    static let resultHandleField = DoorFieldDescriptor.string("result_handle", "Opaque handle from the bounded_tool_result receipt.").nullable()
    static let resumeField = DoorFieldDescriptor.bool("continue", """
        Continue this turn's last successful read; page is ignored. With query or raw, reads that way: the same read goes on, \
        a different one starts at its page 0. result_handle explicitly changes result. Name result_handle for the first read.
        """).nullable()
    static let pageField = DoorFieldDescriptor.int("page", """
        Zero-based whole-number page index. Omit or null starts at 0; follow next_page while has_more is true. Keep query and \
        raw unchanged while paging.
        """).nullable()
    static let pagesField = DoorFieldDescriptor.int("pages", """
        How many pages to read in this one answer, from page onward; omit to read as many as one answer holds (an explicit \
        raw read takes one). The answer says pages_read and where to go on; follow next_call for the rest.
        """).nullable()
    static let queryField = DoorFieldDescriptor.string("query", """
        Return the lines holding the phrase as written, case-insensitively; only when it is nowhere, the lines holding \
        a word, from sections containing every whitespace-separated word (query_read_as says which). A long line gives a \
        window around the match. Keep query while paging; start at page 0 when changing it. Empty reads all sections whole.
        """).nullable()
    static let rawField = DoorFieldDescriptor.bool("raw", """
        Exact original bytes instead of sections, only for reconstruction or oversized values. Separate 8000-byte pages may \
        split sentences/JSON; concatenate from page 0 through raw_page_count pages.
        """).nullable()
    static let selectField = DoorFieldDescriptor.string("select", """
        Only these fields of the whole retained result, as comma-separated paths ("rows.id, rows.title, total"); a list reached by name \
        gives the field of every row. Instead of paging when you need a few fields of a large result.
        """).nullable()
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "Current conversation id; the app fills this in.").nullable()
    static let doorFields: [DoorFieldDescriptor] = [resultHandleField, resumeField, pageField, pagesField, queryField, rawField, selectField,
                                                    sessionIDField]
    let resultHandle: String?
    let resume: Bool?
    let page: DoorNumberLiteral?
    let pages: DoorNumberLiteral?
    let query: String?
    let raw: Bool?
    let select: String?
    let sessionID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        resultHandle = try door.string(Self.resultHandleField)
        resume = try door.bool(Self.resumeField)
        page = try door.numberLiteral(Self.pageField)
        pages = try door.numberLiteral(Self.pagesField)
        query = try door.string(Self.queryField)
        raw = try door.bool(Self.rawField)
        select = try door.string(Self.selectField)
        sessionID = try door.string(Self.sessionIDField)
    }
}
