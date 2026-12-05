import PersistenceCore
// Blueprint: | `AgentContactsArgs.swift` | Declared arguments for `AgentContactsArgs` |

struct AgentContactsArgs: DoorArgs {
    static let rootSchemaConstraints: [String: JSONValue] = ["additionalProperties": .bool(false)]
    static let detailsField = DoorFieldDescriptor.bool("details").nullable()
    static let discoverField = DoorFieldDescriptor.stringBoolOrNull("discover", "true, or a name to find.", booleanFirst: true)
    static let doorFields: [DoorFieldDescriptor] = [detailsField, discoverField]
    let details: Bool?
    let discover: DoorStringOrBool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        details = try door.bool(Self.detailsField)
        discover = try door.stringOrBool(Self.discoverField)
    }
}
