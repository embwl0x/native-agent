import Foundation
// Blueprint: | `BotDeleteArgs.swift` | Declared arguments for `BotDeleteArgs` |

struct BotDeleteArgs: StandingBotArgs {
    static let idField = DoorFieldDescriptor.string("id", "Which helper: id is its UUID from bot.list, or its exact name.", required: true)
    static let doorFields = [idField]

    let id: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.string(Self.idField)!
    }
}
