import PersistenceCore
import MindCore
// Blueprint: | `ToolResultPageArgs.swift` | Declared arguments for `ToolResultPageArgs` |

struct ToolResultPageArgs: DoorArgs {
    static let resultHandleField = DoorFieldDescriptor.string("result_handle",
        "A bounded_tool_result handle or, in a script this turn, a result_handle from observations.", required: true)
    static let pageField = DoorFieldDescriptor.int("page", """
        Zero-based whole-number page index. Omit or null starts at 0; follow next_page while has_more is true. A query's page past \
        the end of its matches answers that query's page 0, saying which page was asked.
        """).nullable()
    static let pagesField = DoorFieldDescriptor.int("pages", """
        How many pages to read in this one answer, from page onward; omit to read as many as one answer holds (an explicit \
        raw read takes one). An answer that joins pages, or holds back a page it had no room for, says pages_read; follow next_call \
        for the rest.
        """).nullable()
    static let queryField = DoorFieldDescriptor.string("query", """
        Return the lines holding the phrase as written, case-insensitively; only when it is nowhere, the lines holding \
        a word, from sections containing every whitespace-separated word (query_read_as says which). A long line gives a \
        window around the match. Keep query while paging: a page reads that page of the query given, and next_call carries it. \
        Empty reads all sections whole.
        """).nullable()
    static let rawField = DoorFieldDescriptor.bool("raw", """
        The retained redacted bytes instead of sections, only for reconstruction or oversized values. Pages of up to 8,000 bytes \
        may split sentences or JSON; each says page_count, its byte offset and page_bytes, so concatenate content from page 0 \
        through page_count - 1. omitted_bytes past 0 says retention cut the tail.
        """).nullable()
    static let selectField = DoorFieldDescriptor.string("select", """
        Only these fields of the whole retained result, as comma-separated paths ("rows.id, rows.title, total"); a list reached by name \
        gives the field of every row. Beside what you name comes only what says whether it is whole: each object on the path keeps its \
        partial, retention and coverage marks, and the list or field you name keeps its paging (has_more, offset, totals, continuations); \
        an object that says it is not whole comes with partial: true wherever a selection carries a number from it. Instead of paging when you need a few fields of a large result.
        """).nullable()
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "Current conversation id; the app fills this in.").nullable()
    static let doorFields: [DoorFieldDescriptor] = [resultHandleField, pageField, pagesField, queryField, rawField, selectField,
                                                    sessionIDField]
    let resultHandle: String
    let page: DoorNumberLiteral?
    let pages: DoorNumberLiteral?
    let query: String?
    let raw: Bool?
    let select: String?
    let sessionID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        resultHandle = try door.requiredString(Self.resultHandleField)
        page = try door.numberLiteral(Self.pageField)
        pages = try door.numberLiteral(Self.pagesField)
        query = try door.string(Self.queryField)
        raw = try door.bool(Self.rawField)
        select = try door.string(Self.selectField)
        sessionID = try door.string(Self.sessionIDField)
    }
}
