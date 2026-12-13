import NativeAgentShared
// Blueprint: | `RecallMemoryArgs.swift` | Declared arguments for `RecallMemoryArgs` |

struct RecallMemoryArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Search text; null in ID page mode.").nullable()
    static let kField = DoorFieldDescriptor.int("k", "Search result count, default 5; null in ID page mode.").nullable()
    static let memoryIDField = DoorFieldDescriptor.string("memory_id", "Exact id of a saved memory. Set query and k to null when paging.", subject: true).nullable()
    static let offsetField = DoorFieldDescriptor.int("offset", """
        Copy next_offset to continue the same query/k (ranked candidate offset), or the same memory_id (character offset). Default 0.
        """).nullable()
    static let maxCharactersField = DoorFieldDescriptor.int("max_characters", """
        Positive. ID mode: page size, capped at 2000. Search: all memory text across the hits, cap 12000, no previews; a hit is \
        shortened only at a sentence end or carries none, and keeps its id and read_more.
        """).nullable()
    static let expectedContentSHA256Field = DoorFieldDescriptor.string("expected_content_sha256", """
        ID mode: content_sha256 from the previous page, supplied by read_more. Null for a first page or search. A mismatch returns \
        record_changed without text.
        """).nullable()
    static let doorFields: [DoorFieldDescriptor] = [queryField, kField, memoryIDField, offsetField, maxCharactersField, expectedContentSHA256Field]
    let query: String?
    let k: DoorNumberLiteral?
    let memoryID: String?
    let offset: DoorNumberLiteral?
    let maxCharacters: DoorNumberLiteral?
    let expectedContentSHA256: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        k = try door.numberLiteral(Self.kField)
        memoryID = try door.string(Self.memoryIDField)
        offset = try door.numberLiteral(Self.offsetField)
        maxCharacters = try door.numberLiteral(Self.maxCharactersField)
        expectedContentSHA256 = try door.string(Self.expectedContentSHA256Field)
    }
}
