import PersistenceCore
// Blueprint: | `JSONValue+GraphInteger.swift` | Exact nonnegative integer projection for graph identities |

extension JSONValue {
    var intForGraph: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(exactly: d.rounded(.towardZero))
        case .string(let s): return Int(s)
        case .bool(let b): return b ? 1 : 0
        default: return nil
        }
    }
}
