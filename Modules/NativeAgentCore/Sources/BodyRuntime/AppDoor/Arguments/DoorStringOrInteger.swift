import PersistenceCore
// Blueprint: | `DoorStringOrInteger.swift` | String-or-integer argument wire form |

enum DoorStringOrInteger: Sendable {
    case string(String)
    case integer(DoorNumberLiteral)

    var wire: JSONValue {
        switch self {
        case .string(let value): .string(value)
        case .integer(let value): value.wire
        }
    }
}
