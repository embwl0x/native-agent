import DeskCore
import PersistenceCore
// Blueprint: | `ArtifactFindArgs.swift` | Declared arguments for `ArtifactFindArgs` |

struct ArtifactFindArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Describe the artifact or its topic in ordinary words.", required: true)
    static let sessionIDField = DoorFieldDescriptor.string("session_id", "Optional exact conversation to search. When supplied, excludes shared Desk links.")
    static let limitField = DoorFieldDescriptor.int("limit", "Maximum artifact candidates, default 6, range 1–12.")
    static let sessionOffsetField = DoorFieldDescriptor.int("session_offset", "Omit initially; use returned continuation for older conversation evidence.")
    static let doorFields: [DoorFieldDescriptor] = [queryField, sessionIDField, limitField, sessionOffsetField]
    let query: String
    let sessionID: String?
    let limit: Int?
    let sessionOffset: Int?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.requiredString(Self.queryField)
        sessionID = try door.string(Self.sessionIDField)
        limit = try door.numberLiteral(Self.limitField)?.wire.exactIntegerValue
        sessionOffset = try door.numberLiteral(Self.sessionOffsetField)?.wire.exactIntegerValue
    }
}
