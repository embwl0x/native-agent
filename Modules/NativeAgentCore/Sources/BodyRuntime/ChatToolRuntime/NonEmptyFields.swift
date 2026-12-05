// Blueprint: | `NonEmptyFields.swift` | A nonempty list of declared fields |

struct NonEmptyFields: Sendable {
    let first: DoorFieldDescriptor
    let rest: [DoorFieldDescriptor]
    init(_ first: DoorFieldDescriptor, _ rest: DoorFieldDescriptor...) {
        self.first = first
        self.rest = rest
    }
    var all: [DoorFieldDescriptor] { [first] + rest }
}
