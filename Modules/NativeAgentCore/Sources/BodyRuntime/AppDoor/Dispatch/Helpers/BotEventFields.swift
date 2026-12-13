import Foundation
import PersistenceCore
// Blueprint: | `BotEventFields.swift` | Declared arguments for `BotEventFields` |

struct BotEventFields: DoorObjectSchema {
    static let sourceField = DoorFieldDescriptor("source", ToolSchema.enumStringSchema(["slack"], "slack: a message in a channel the Slack connector receives."), required: true)
    static let filterField = DoorFieldDescriptor.string("filter", "The Slack channel ID such as C0123ABCD. Slack delivers IDs, never names.", required: true)
    static let keywordField = DoorFieldDescriptor("keyword", ToolSchema.nullable(ToolSchema.strSchema("Optional word the event text must contain.")), required: false)
    static let doorFields = NonEmptyFields(sourceField, filterField, keywordField)

    let source: String
    let filter: String
    let keyword: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        _ = door.omit { _, value in value == .null }
        source = try door.string(Self.sourceField, normalizing: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })!
        filter = try door.string(Self.filterField)!
        keyword = try door.string(Self.keywordField)
    }
}
