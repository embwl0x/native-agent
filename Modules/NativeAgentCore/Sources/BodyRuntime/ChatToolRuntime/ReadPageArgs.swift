import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ReadPageArgs.swift` | Declared arguments for `ReadPageArgs` |

struct ReadPageArgs: DoorArgs {
    static let urlField = DoorFieldDescriptor.string("url", "Public http(s) URL to read.", required: true)
    static let findField = DoorFieldDescriptor.string("find", """
        Words to find, case-insensitively; every word must occur in the matching paragraph. Returns up to eight matching paragraphs \
        and their surroundings, in source order; omissions are stated in selection.
        """)
    static let aroundField = DoorFieldDescriptor("paragraphs_around", ToolSchema.intSchema("Whole paragraphs shown on each side of a find match (paragraphs, not characters); default 1, from 0 through 3.", minimum: 0,
        maximum: 3), required: false)
    static let fullField = DoorFieldDescriptor("full", ToolSchema.boolSchema("""
        With find: return the whole extracted text instead of the matching passages. Without find the whole text is returned \
        anyway; large results are paged.
        """), required: false)
    static let rawField = DoorFieldDescriptor("raw", ToolSchema.boolSchema("""
        Read the original fetched-text view instead of its sense, with raw provenance; find/full still control the text selection.
        """), required: false)
    static let wrongField = DoorFieldDescriptor("wrong", ToolSchema.boolSchema("""
        Mark the sense view wrong, read the original view and, after a successful read, offer sense repair guidance. Does not \
        repair it automatically.
        """), required: false)
    static let whyField = DoorFieldDescriptor.string("why", "Optional one-sentence explanation when reporting a wrong sense view.")
    static let doorFields = [urlField, findField, aroundField, fullField, rawField, wrongField, whyField]
    let url: String
    let find: String?
    let around: DoorNumberLiteral?
    let full: Bool?
    let raw: Bool?
    let wrong: Bool?
    let why: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        url = try door.requiredString(Self.urlField)
        find = try door.string(Self.findField)
        around = try door.numberLiteral(Self.aroundField)
        full = try door.bool(Self.fullField)
        raw = try door.bool(Self.rawField)
        wrong = try door.bool(Self.wrongField)
        why = try door.string(Self.whyField)
    }

    var wire: [String: JSONValue] {
        [
            Self.urlField.name: .string(url),
            Self.findField.name: find.map(JSONValue.string),
            Self.aroundField.name: around?.wire,
            Self.fullField.name: full.map(JSONValue.bool),
            Self.rawField.name: raw.map(JSONValue.bool),
            Self.wrongField.name: wrong.map(JSONValue.bool),
            Self.whyField.name: why.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}
