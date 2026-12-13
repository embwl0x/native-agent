import PersistenceCore
// Blueprint: | `MemoryRootArguments.swift` | Declared arguments shared by memory-root actions |

struct MemoryRootArguments: DoorObjectSchema {
    static let ways = MemoryRoot.How.stated.map(\.rawValue)
    static let spelling = "[{how:\(ways.joined(separator: "|")),by?,since?}]"
    static let howField = DoorFieldDescriptor.suggestedString("how", ways, "Use " + ways.joined(separator: ", ") + ".", required: true)
    static let byField = DoorFieldDescriptor.string("by")
    static let sinceField = DoorFieldDescriptor.string("since")
    static let doorFields = NonEmptyFields(howField, byField, sinceField)
    let how: String
    let by: String?
    let since: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        guard let how = try door.string(Self.howField) else { throw DoorDecodeError(path: "$.how", accepted: "a string") }
        self.how = how
        by = try door.string(Self.byField)
        since = try door.string(Self.sinceField)
    }
}
