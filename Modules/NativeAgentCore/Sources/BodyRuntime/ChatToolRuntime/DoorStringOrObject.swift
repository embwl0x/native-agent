import PersistenceCore
// Blueprint: | `DoorStringOrObject.swift` | String-or-object argument wire form |

enum DoorStringOrObject: Sendable {
    case string(String)
    case object([String: JSONValue])

    var wire: JSONValue {
        switch self {
        case .string(let value): .string(value)
        case .object(let value): .object(value)
        }
    }
}
