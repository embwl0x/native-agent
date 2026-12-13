import PersistenceCore
import GRDB
// Blueprint: | `JSONValue+GraphInteger.swift` | Exact nonnegative integer projection for graph identities |

extension JSONValue {
    package var intForGraph: Int? {
        guard let value = exactIntegerValue, value >= 0 else { return nil }
        return value
    }
}

extension DatabaseValue {
    var graphMentionCount: Int64? {
        let count: JSONValue
        switch storage {
        case .int64(let value): count = .int(value)
        case .double(let value): count = .double(value)
        default: return nil
        }
        return count.intForGraph.map { Int64($0) }
    }
}
