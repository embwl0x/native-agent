import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Spotlight.swift` | Spotlight schema and dispatch binding |

private struct MacSpotlightSearchArgs: ForwardedIntegrationArgs {
    static let queryField = DoorFieldDescriptor.string("query", """
        Spotlight words or predicate. Exact filename: kMDItemFSName == \"hello.txt\". Alias 'q' is also accepted.
        """)
    static let qField = DoorFieldDescriptor.string("q", "Alias for 'query'.")
    static let nameField = DoorFieldDescriptor.string("name", "Filename contains this text, case-insensitive (files named …); use instead of query.")
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Maximum paths (1-200, default 10)."), required: false)
    static let doorFields = [queryField, qField, nameField, limitField]
    let wire: [String: JSONValue]
}

extension PersonalAppActions {
    static func spotlightActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacSpotlightSearchArgs.self, name: "mac_spotlight_search", answers: FoundFiles.self,
                run: MacSpotlightSearchArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.spotlight, .read),
                description: """
                    Spotlight Read in home and Applications. Words can match contents. For shared drives use files.list on the mounted folder.
                    """
            ),
        ]
    }
}
