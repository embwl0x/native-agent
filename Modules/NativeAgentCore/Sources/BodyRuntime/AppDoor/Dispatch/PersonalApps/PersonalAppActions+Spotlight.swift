import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Spotlight.swift` | Spotlight schema and dispatch binding |

private struct MacSpotlightSearchArgs: PersonalIntegrationArgs {
    static let queryField = DoorFieldDescriptor.string("query", """
        Spotlight words or predicate. Exact filename: kMDItemFSName == \"hello.txt\". Alias 'q' is also accepted.
        """)
    static let qField = DoorFieldDescriptor.string("q", "Alias for 'query'.")
    static let nameField = DoorFieldDescriptor.string("name", "Filename contains this text, case-insensitive (files named …); use instead of query.")
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Maximum paths (1-200, default 10)."), required: false)
    static let doorFields = [queryField, qField, nameField, limitField]
    let query: String?
    let q: String?
    let name: String?
    let limit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        q = try door.string(Self.qField)
        name = try door.string(Self.nameField)
        limit = try door.numberLiteral(Self.limitField)
    }

    var wire: [String: JSONValue] {
        [
            Self.queryField.name: query.map(JSONValue.string),
            Self.qField.name: q.map(JSONValue.string),
            Self.nameField.name: name.map(JSONValue.string),
            Self.limitField.name: limit?.wire,
        ].compactMapValues { $0 }
    }
}

extension PersonalAppActions {
    static func spotlightActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacSpotlightSearchArgs.self, name: "mac_spotlight_search",
                run: MacSpotlightSearchArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.spotlight, .read),
                description: """
                    Search the Mac with Spotlight and return file paths plus modified_at and added_at dates in files (null when unavailable). Plain \
                    words can match file contents; use an exact-name predicate for a filename. Read-only; requires Spotlight -> Read permission.
                    """
            ),
        ]
    }
}
