import PersistenceCore
// Blueprint: | `StudioJournalAmendArgs.swift` | Declared arguments for `StudioJournalAmendArgs` |

struct StudioJournalAmendArgs: DoorArgs {
    static func isTransportMetadata(_ key: String) -> Bool { ["__session_id", "session_id", "sessionId"].contains(key) }
    static let entryIDField = DoorFieldDescriptor.string("entry_id", "The exact entry_id of the entry being corrected (from studio.journal or studio.recall).", required: true)
    static let reasonField = DoorFieldDescriptor.string("reason", """
        Why it is wrong, in your own words. Required — a correction with no reason is a rewrite wearing a date.
        """, required: true)
    static let correctionField = DoorFieldDescriptor.string("correction", "What now stands: the corrected wording, or the correction as a standalone note. Required.", required: true)
    static let supersedesField = DoorFieldDescriptor.string("supersedes", """
        Optional. A passage quoted verbatim from that entry's response, appearing exactly once. It is kept and struck through \
        with the correction beside it. Omit to append a dated correction block instead.
        """)
    static let doorFields = [entryIDField, reasonField, correctionField, supersedesField]
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]

    let entryID: String
    let reason: String
    let correction: String
    let supersedes: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        entryID = try door.string(Self.entryIDField)!
        reason = try door.string(Self.reasonField)!
        correction = try door.string(Self.correctionField)!
        supersedes = try door.string(Self.supersedesField)
    }
}
