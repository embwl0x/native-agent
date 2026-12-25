import PersistenceCore
// Blueprint: | `LifeCopy+Entry.swift` | `CopyEntry`: one copy of the agent as the backup actions answer and take it |

public struct CopyEntry: DoorThing {
    public static let kind = "copy"

    public let id: String
    public let detail: String
    public let createdAt: String?
    public let withheld: Int?
    public let restore: String?

    public init(id: String, detail: String, createdAt: String? = nil, withheld: Int? = nil, restore: String? = nil) {
        self.id = id
        self.detail = detail
        self.createdAt = createdAt
        self.withheld = withheld
        self.restore = restore
    }
}
