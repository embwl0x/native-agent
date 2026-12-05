// Blueprint: | `MacNoArgs.swift` | Empty arguments for location and remote node listing |

struct MacNoArgs: DoorArgs {
    static let doorFields: [DoorFieldDescriptor] = []

    init(door: inout DoorObjectDecoder) {}
}
