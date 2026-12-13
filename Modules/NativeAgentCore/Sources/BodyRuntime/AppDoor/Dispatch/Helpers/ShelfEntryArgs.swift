import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ShelfEntryArgs.swift` | Declared arguments for `ShelfEntryArgs` |

struct ShelfEntryArgs: StandingBotArgs {
    static let idField = DoorFieldDescriptor("id", ToolSchema.nullable(ToolSchema.strSchema("Exact shelf entry UUID; omit to read the latest reply for a named bot.")), required: false)
    static let botIDField = DoorFieldDescriptor("bot_id", ToolSchema.nullable(ToolSchema.strSchema("Bot name or UUID when selecting its latest reply; with id, the expected bot UUID.")), required: false)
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
        id = try door.string(Self.idField)
        botID = try door.string(Self.botIDField)
        markRead = try door.bool(Self.markReadField)
        saveTo = try door.string(Self.saveToField)
    }
}
