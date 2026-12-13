import PersistenceCore
// Blueprint: | `MessageFacts.swift` | Project acceptance, reach and read evidence for an exact message. |

enum MessageFacts {
    static func evidence(_ boundary: String, _ id: String, state: String = "observed") -> JSONValue {
        .object(["state": .string(state), "boundary": .string(boundary), "id": .string(id)])
    }

    static func project(id: String, accepted: JSONValue?, reached: JSONValue? = nil,
                        read: JSONValue? = nil, readWith: JSONValue? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(id),
            "accepted": accepted ?? unknown("message_admission", id, "No exact admission record was available."),
            "reached": reached ?? unknown("recipient_receipt", id, "No exact recipient-side receipt was available."),
            "read": read ?? unknown("read_receipt_or_answer", id, "No exact read receipt or attributed answer was available.")]
        fields["read_with"] = readWith
        return .object(fields)
    }

    private static func unknown(_ boundary: String, _ id: String, _ reason: String) -> JSONValue {
        .object(["state": .string("unknown"), "boundary": .string(boundary), "id": .string(id), "reason": .string(reason)])
    }

    static func locator(_ action: String, _ args: [String: JSONValue]) -> JSONValue {
        .object(["action": .string(action), "args": .object(args)])
    }
}
