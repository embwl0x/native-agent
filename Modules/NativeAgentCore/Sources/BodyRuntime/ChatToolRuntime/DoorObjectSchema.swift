import PersistenceCore
// Blueprint: | `DoorObjectSchema.swift` | Declared fields and constraints of a typed object |

protocol DoorObjectSchema: Sendable {
    static var doorFields: NonEmptyFields { get }
    static var constraints: [String: JSONValue] { get }
    init(door: inout DoorObjectDecoder) throws(DoorDecodeError)
}

extension DoorObjectSchema {
    static var constraints: [String: JSONValue] { ["additionalProperties": .bool(false)] }
}
