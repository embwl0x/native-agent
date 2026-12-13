import PersistenceCore
// Blueprint: | `DoorStringOrList.swift` | String-or-list argument wire form |

enum DoorStringOrList: Sendable {
    case string(String)
    case list([String])

    var wire: JSONValue {
        switch self {
        case .string(let value): .string(value)
        case .list(let value): .array(value.map(JSONValue.string))
        }
    }

    var values: [String] {
        switch self {
        case .string(let text): [text]
        case .list(let words): words
        }
    }
}
