// Blueprint: | `StudioShelfReadArgs.swift` | Declared arguments for `StudioShelfReadArgs` |

struct StudioShelfReadArgs: DoorArgs {
    static let doorFields: [DoorFieldDescriptor] = []
    static func isTransportMetadata(_ key: String) -> Bool { key == "__session_id" }

    init(door: inout DoorObjectDecoder) {}
}
