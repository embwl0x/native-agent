import PersistenceCore
// Blueprint: | `ConnectorRecord+Entry.swift` | `ConnectorEntry`: one connected account as the connector actions answer and take it |

public struct ConnectorEntry: DoorThing {
    public static let kind = "connector"

    public let id: String
    public let name: String
    public let enabled: Bool
    public let changed: Bool
    public let detail: String

    public init(_ connector: ConnectorRecord, enabled: Bool, changed: Bool, detail: String) {
        id = connector.id
        name = connector.name
        self.enabled = enabled
        self.changed = changed
        self.detail = detail
    }
}
