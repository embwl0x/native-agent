import PersistenceCore
// Blueprint: | `DoorNumberLiteral.swift` | Exact numeric literal accepted at the door |

enum DoorNumberLiteral: Sendable {
    case int(Int64)
    case double(Double)

    var wire: JSONValue {
        switch self {
        case .int(let value): .int(value)
        case .double(let value): .double(value)
        }
    }
}
