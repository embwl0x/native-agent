import PersistenceCore
// Blueprint: | `Dictionary+SessionID.swift` | Checked session identity projected from JSON metadata |

extension Dictionary where Key == String, Value == JSONValue {
    var sessionIdString: String? {
        if case .string(let sessionId)? = self["sessionId"] {
            return sessionId
        }
        return nil
    }
}
