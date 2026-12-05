import PersistenceCore
// Blueprint: | `DeskReadOffset.swift` | Declared arguments for `DeskReadOffset` |

struct DeskReadOffset: Sendable {
    let value: Int
    let pageOffset: Int

    init?(door: inout DoorObjectDecoder, field: DoorFieldDescriptor) throws(DoorDecodeError) {
        guard let raw = try door.value(field) else { return nil }
        guard let number = raw.exactIntegerValue else {
            throw DoorDecodeError(path: door.path + "." + field.name, accepted: "an integer")
        }
        value = number
        if case .int = raw { pageOffset = number } else { pageOffset = 0 }
    }
}
