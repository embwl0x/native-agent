import PersistenceCore
// Blueprint: | `JSONValue+ExactInteger.swift` | Exact JSON integer extraction without number coercion |

extension JSONValue {
    var integer: Int64? { if case .int = self { integerValue } else { nil } }
}
