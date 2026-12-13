import PersistenceCore
// Blueprint: | `EmptyPersonalIntegrationArgs.swift` | Empty connector argument shape |

struct EmptyPersonalIntegrationArgs: PersonalIntegrationArgs {
    static let doorFields: [DoorFieldDescriptor] = []
    var wire: [String: JSONValue] { [:] }
    init(door: inout DoorObjectDecoder) {}
}
