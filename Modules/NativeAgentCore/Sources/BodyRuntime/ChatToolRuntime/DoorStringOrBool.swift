import PersistenceCore
// Blueprint: | `DoorStringOrBool.swift` | String-or-boolean argument wire form |

enum DoorStringOrBool: Sendable {
    case string(String)
    case bool(Bool)

    var wire: JSONValue {
        switch self {
        case .string(let value): .string(value)
        case .bool(let value): .bool(value)
        }
    }
}
