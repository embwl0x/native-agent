import PersistenceCore
// Blueprint: | `MessageFacts.swift` | The acceptance, reach and read evidence held for an exact message; a boundary with none is left out. |

enum MessageFacts {
    static func evidence(_ boundary: String, _ id: String, state: String = "observed") -> JSONValue {
        .object(["state": .string(state), "boundary": .string(boundary), "id": .string(id)])
    }

    static func project(id: String, accepted: JSONValue?, reached: JSONValue? = nil,
                        read: JSONValue? = nil, readWith: JSONValue? = nil) -> JSONValue {
        .object(["id": .string(id), "accepted": accepted, "reached": reached, "read": read, "read_with": readWith].compactMapValues { $0 })
    }

    static func locator(_ action: String, _ args: [String: JSONValue]) -> JSONValue {
        .object(["action": .string(action), "args": .object(args)])
    }
}
