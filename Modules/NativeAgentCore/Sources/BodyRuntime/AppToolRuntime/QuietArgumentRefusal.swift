import PersistenceCore
// Blueprint: | `QuietArgumentRefusal.swift` | Typed argument refusal from an app-owned operation |

public struct QuietArgumentRefusal: Error {
    public let json: JSONValue
    public init(_ json: JSONValue) { self.json = json }
}
