import Foundation
// Blueprint: | `BotIntervalFields.swift` | Declared arguments for `BotIntervalFields` |

struct BotIntervalFields: DoorObjectSchema {
    static func secondsField(minimum: TimeInterval?) -> DoorFieldDescriptor {
        DoorFieldDescriptor("seconds", ActionDescriptor.numSchema(minimum: minimum), required: true)
    }
    static let doorFields = NonEmptyFields(secondsField(minimum: nil))
    let seconds: Double

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        seconds = try door.number(door.declaredField("seconds"))!
    }
}
