import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ShelfEntryArgs.swift` | Declared arguments for `ShelfEntryArgs` |

struct ShelfEntryArgs: StandingBotArgs {
    static let idField = DoorFieldDescriptor("id", ThingArgument.nullable(ThingArgument.schema(BotReply.self, "The exact reply; omit to read the named bot's latest.")), required: false)
    static let botIDField = DoorFieldDescriptor("bot_id", ThingArgument.nullable(ThingArgument.schema(BotEntry.self, "The bot, or its name, when selecting its latest reply; with id, the expected bot.")), required: false)
    static let markReadField = DoorFieldDescriptor("mark_read", ToolSchema.nullable(ToolSchema.boolSchema("Mark the returned entry read. Default true; false reads without acknowledgement.")), required: false)
    static let saveToField = DoorFieldDescriptor("save_to", ToolSchema.nullable(ToolSchema.strSchema("""
        Folder to save the reply's attached files into, as Save does on the Helpers shelf. Each file keeps its own name; a file already \
        there is never replaced. A folder outside the trusted workspace asks the user for file access.
        """)), required: false)
    static let doorFields = [idField, botIDField, markReadField, saveToField]

    let id: String?
    let botID: String?
    let markRead: Bool?
    let saveTo: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        _ = door.omit { _, value in value == .string("") }
        id = try door.thingID(Self.idField)
        botID = try door.thingID(Self.botIDField)
        markRead = try door.bool(Self.markReadField)
        saveTo = try door.string(Self.saveToField)
    }
}
