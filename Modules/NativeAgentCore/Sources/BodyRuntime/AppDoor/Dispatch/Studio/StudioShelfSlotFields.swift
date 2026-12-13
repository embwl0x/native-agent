import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `StudioShelfSlotFields.swift` | Declared arguments for `StudioShelfSlotFields` |

struct StudioShelfSlotFields: DoorObjectSchema {
    static let entryIDField = DoorFieldDescriptor.string("entry_id", "Exact existing journal entry ID.", required: true)
    static let titleField = DoorFieldDescriptor.string("title",
        "Required chosen short title, at most \(StudioWorkingShelf.maximumTitleBytes) UTF-8 bytes on one line.", required: true)
    static let selectedSentenceField = DoorFieldDescriptor.string("selected_sentence", """
        One complete sentence verbatim from the selected journal field, including its terminator. Fragments and \
        multiple sentences are refused. The encounter must have work refs. Never paraphrase.
        """, required: true)
    static let quoteFieldField = DoorFieldDescriptor("quote_field", ToolSchema.enumStringSchema(StudioWorkingShelf.quoteFields,
        "Journal field to quote. Defaults to \(StudioWorkingShelf.defaultQuoteField)."), required: false)
    static let limitationField = DoorFieldDescriptor.string("limitation",
        "Optional limitation or counterexample. Defaults to \(StudioWorkingShelf.defaultLimitation).")
    static let doorFields = NonEmptyFields(entryIDField, titleField, selectedSentenceField, quoteFieldField, limitationField)

    let entryID: String
    let title: String
    let selectedSentence: String
    let quoteField: String?
    let limitation: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        entryID = try door.string(Self.entryIDField)!
        title = try door.string(Self.titleField)!
        selectedSentence = try door.string(Self.selectedSentenceField)!
        quoteField = try door.string(Self.quoteFieldField)
        limitation = try door.string(Self.limitationField)
    }
}
