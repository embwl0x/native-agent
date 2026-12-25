import Foundation
// Blueprint: | `BotDeleteArgs.swift` | Declared arguments for `BotDeleteArgs` |

struct BotDeleteArgs: StandingBotArgs {
    static let idField = DoorFieldDescriptor.thing("id", BotEntry.self, "Which helper, or its exact name.", required: true)
    static let doorFields = [idField]

    let id: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.thingID(Self.idField) ?? ""
    }
}
