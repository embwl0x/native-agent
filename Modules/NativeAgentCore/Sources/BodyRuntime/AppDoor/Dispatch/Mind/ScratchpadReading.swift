import PersistenceCore
// Blueprint: | `ScratchpadReading.swift` | What reading a conversation's scratchpad answers: one key's value, or its keys and entries |

struct ScratchpadReading: DoorAnswer {
    let sessionID: String
    let found: Bool
    var key: String?
    var value: JSONValue?
    var keys: [String]?
    var entries: [String: JSONValue]?
    var truncated: Bool?
}
