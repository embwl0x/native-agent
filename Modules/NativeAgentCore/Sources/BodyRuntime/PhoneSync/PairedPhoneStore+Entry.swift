import PersistenceCore
// Blueprint: | `PairedPhoneStore+Entry.swift` | `PhoneEntry`: one iPhone as the pairing actions answer and take it |

public struct PhoneEntry: DoorThing {
    public static let kind = "phone"

    public let id: String
    public let changed: Bool
    public let detail: String

    public init(id: String, changed: Bool, detail: String) {
        self.id = id
        self.changed = changed
        self.detail = detail
    }
}
