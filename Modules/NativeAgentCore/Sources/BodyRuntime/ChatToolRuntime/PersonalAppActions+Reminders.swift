import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import DeskCore
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Reminders.swift` | Reminders schemas and dispatch bindings |

private struct MacRemindersQueryArgs: PersonalIntegrationArgs {
    static let queryField = DoorFieldDescriptor.string("query", "Optional text to find in titles or notes (case insensitive).")
    static let listNameField = DoorFieldDescriptor.string("list_name", "Optional list-name filter (case insensitive contains).")
    static let dueStartField = DoorFieldDescriptor("due_start", ActionDescriptor.stringOrIntSchema("""
        Inclusive due-range start: today, tomorrow, yesterday, this week or next week start in the Mac's time zone. Also accepts ISO-8601, \
        local YYYY-MM-DD, or epoch seconds.
        """), required: false)
    static let dueEndField = DoorFieldDescriptor("due_end", ActionDescriptor.stringOrIntSchema("Exclusive due-range end, same formats as due_start; a date word ends with that day or week. Undated tasks are excluded."), required: false)
    static let splitDueAtField = DoorFieldDescriptor("split_due_at", ActionDescriptor.stringOrIntSchema("""
        Optional due-date boundary, same formats as due_start. Adds before and on_or_after pages from the same snapshot, each with its own total and \
        next_offset using the requested offset/limit; undated tasks are excluded from these parts.
        """), required: false)
    static let undatedOnlyField = DoorFieldDescriptor("undated_only", ToolSchema.boolSchema("Return only tasks with no due date; cannot be combined with a due range or split_due_at."), required: false)
    static let includeCompletedField = DoorFieldDescriptor("include_completed", ToolSchema.boolSchema("Include completed reminders (default false)."), required: false)
    static let sortField = DoorFieldDescriptor.string("sort", "due (default: soonest due first, undated last) or changed (most recently made or edited first).")
    static let offsetField = DoorFieldDescriptor("offset", ToolSchema.intSchema("Result offset (default 0); use next_offset from the preceding page."), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("""
        Maximum reminders per page from one native snapshot, independently for split parts (1-200, default 20).
        """), required: false)
    static let doorFields = [
        queryField, listNameField, dueStartField, dueEndField, splitDueAtField, undatedOnlyField,
        includeCompletedField, sortField, offsetField, limitField
    ]
    let query: String?
    let listName: String?
    let dueStart: DoorStringOrInteger?
    let dueEnd: DoorStringOrInteger?
    let splitDueAt: DoorStringOrInteger?
    let undatedOnly: Bool?
    let includeCompleted: Bool?
    let sort: String?
    let offset: DoorNumberLiteral?
    let limit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.string(Self.queryField)
        listName = try door.string(Self.listNameField)
        dueStart = try door.stringOrInteger(Self.dueStartField)
        dueEnd = try door.stringOrInteger(Self.dueEndField)
        splitDueAt = try door.stringOrInteger(Self.splitDueAtField)
        undatedOnly = try door.bool(Self.undatedOnlyField)
        includeCompleted = try door.bool(Self.includeCompletedField)
        sort = try door.string(Self.sortField)
        offset = try door.numberLiteral(Self.offsetField)
        limit = try door.numberLiteral(Self.limitField)
    }

    var wire: [String: JSONValue] {
        [
            Self.queryField.name: query.map(JSONValue.string),
            Self.listNameField.name: listName.map(JSONValue.string),
            Self.dueStartField.name: dueStart?.wire,
            Self.dueEndField.name: dueEnd?.wire,
            Self.splitDueAtField.name: splitDueAt?.wire,
            Self.undatedOnlyField.name: undatedOnly.map(JSONValue.bool),
            Self.includeCompletedField.name: includeCompleted.map(JSONValue.bool),
            Self.sortField.name: sort.map(JSONValue.string),
            Self.offsetField.name: offset?.wire,
            Self.limitField.name: limit?.wire,
        ].compactMapValues { $0 }
    }
}

private struct MacRemindersReadArgs: PersonalIntegrationArgs {
    static let idField = DoorFieldDescriptor.string("id", "Exact reminder id from a reminder query, read or creation.", required: true)
    static let doorFields = [idField]
    let id: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
    }

    var wire: [String: JSONValue] {
        [
            Self.idField.name: .string(id),
        ]
    }
}

private struct MacRemindersListDueTodayArgs: PersonalIntegrationArgs {
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("""
        Maximum reminders per part, independently (1-200, default 50). Counts and total include unreturned reminders.
        """), required: false)
    static let doorFields = [limitField]
    let limit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        limit = try door.numberLiteral(Self.limitField)
    }

    var wire: [String: JSONValue] {
        [
            Self.limitField.name: limit?.wire,
        ].compactMapValues { $0 }
    }
}

private struct MacRemindersCreateArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Reminder title (required).", required: true)
    static let notesField = DoorFieldDescriptor.string("notes", "Optional notes.")
    static let dueDateField = DoorFieldDescriptor("due_date", ActionDescriptor.stringOrIntSchema("Optional due date: a local date word, ISO-8601, or epoch seconds."), required: false)
    static let listNameField = DoorFieldDescriptor.string("list_name", "Optional list name — defaults to the default list when omitted.")
    static let doorFields = [titleField, notesField, dueDateField, listNameField]
    let title: String
    let notes: String?
    let dueDate: DoorStringOrInteger?
    let listName: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.requiredString(Self.titleField)
        notes = try door.string(Self.notesField)
        dueDate = try door.stringOrInteger(Self.dueDateField)
        listName = try door.string(Self.listNameField)
    }

    var wire: [String: JSONValue] {
        [
            Self.titleField.name: .string(title),
            Self.notesField.name: notes.map(JSONValue.string),
            Self.dueDateField.name: dueDate?.wire,
            Self.listNameField.name: listName.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

private struct MacRemindersListRenameArgs: PersonalIntegrationArgs {
    static let listField = DoorFieldDescriptor.string("list", "Exact existing Reminders list name.", required: true)
    static let newNameField = DoorFieldDescriptor.string("new_name", "New nonempty, unique list name.", required: true)
    static let doorFields = [listField, newNameField]
    let list: String
    let newName: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        list = try door.requiredString(Self.listField)
        newName = try door.requiredString(Self.newNameField)
    }

    var wire: [String: JSONValue] {
        [
            Self.listField.name: .string(list),
            Self.newNameField.name: .string(newName),
        ]
    }
}

private struct MacRemindersListCreateArgs: PersonalIntegrationArgs {
    static let nameField = DoorFieldDescriptor.string("name", "Nonempty, unique name for the new Reminders list.", required: true)
    static let doorFields = [nameField]
    let name: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        name = try door.requiredString(Self.nameField)
    }

    var wire: [String: JSONValue] {
        [
            Self.nameField.name: .string(name),
        ]
    }
}

private struct MacRemindersUpdateArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "New nonempty title; omitted leaves it unchanged.")
    static let notesField = DoorFieldDescriptor.string("notes", "New notes; omitted leaves them unchanged. Use clear_fields to remove them.")
    static let dueDateField = DoorFieldDescriptor("due_date", ActionDescriptor.stringOrIntSchema("""
        New due date: a local date word, ISO-8601, local YYYY-MM-DD, or epoch seconds. Use clear_fields to remove it.
        """), required: false)
    static let clearFieldsField = DoorFieldDescriptor("clear_fields", ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.enumStringSchema(["notes", "due_date"])),
        ("description", .string("Fields to clear: notes or due_date. Do not also supply a value for a cleared field."))]), required: false)
    static let doorFields = [MacRemindersReadArgs.idField, titleField, notesField, dueDateField, clearFieldsField]
    let id: String
    let title: String?
    let notes: String?
    let dueDate: DoorStringOrInteger?
    let clearFields: [String]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(MacRemindersReadArgs.idField)
        title = try door.string(Self.titleField)
        notes = try door.string(Self.notesField)
        dueDate = try door.stringOrInteger(Self.dueDateField)
        clearFields = try door.strings(Self.clearFieldsField)
    }

    var wire: [String: JSONValue] {
        [
            MacRemindersReadArgs.idField.name: .string(id),
            Self.titleField.name: title.map(JSONValue.string),
            Self.notesField.name: notes.map(JSONValue.string),
            Self.dueDateField.name: dueDate?.wire,
            Self.clearFieldsField.name: clearFields.map { .array($0.map(JSONValue.string)) },
        ].compactMapValues { $0 }
    }
}

private struct MacRemindersCompleteArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "The reminder's exact title (case aside).")
    static let idField = DoorFieldDescriptor.string("id", "Reminder id from reminders.due_today, when known.")
    static let doorFields = [titleField, idField]
    let title: String?
    let id: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.string(Self.titleField)
        id = try door.string(Self.idField)
    }

    var wire: [String: JSONValue] {
        [
            Self.titleField.name: title.map(JSONValue.string),
            Self.idField.name: id.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

private struct MacRemindersDeleteArgs: PersonalIntegrationArgs {
    static let idField = DoorFieldDescriptor.string("id", "Exact reminder id from reminders.create or reminders.due_today.", required: true)
    static let expectedTitleField = DoorFieldDescriptor.string("expected_title", "Exact title observed for this reminder.", required: true)
    static let doorFields = [idField, expectedTitleField]
    let id: String
    let expectedTitle: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        id = try door.requiredString(Self.idField)
        expectedTitle = try door.requiredString(Self.expectedTitleField)
    }

    var wire: [String: JSONValue] {
        [
            Self.idField.name: .string(id),
            Self.expectedTitleField.name: .string(expectedTitle),
        ]
    }
}

extension PersonalAppActions {
    static func reminderReads() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacRemindersQueryArgs.self, name: "mac_reminders_query",
                run: MacRemindersQueryArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    Find Mac Reminders across all dates, including undated tasks. Searches titles and notes; incomplete reminders by default. \
                    Read-only; requires Reminders → Read permission. Follow next_offset with the same filters for more results.
                    """
            ),
            ActionDescriptor(EmptyPersonalIntegrationArgs.self, name: "mac_reminders_lists",
                run: EmptyPersonalIntegrationArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    List every Mac Reminders list with its id, source, write access and how many reminders are still open in it. Read-only; \
                    requires Reminders → Read permission.
                    """
            ),
            ActionDescriptor(MacRemindersReadArgs.self, name: "mac_reminders_read",
                run: MacRemindersReadArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    Read exactly one Mac Reminder by id, regardless of due date or completion. Returns current title, list, due date, completion \
                    and full notes. Read-only; requires Reminders → Read permission.
                    """
            ),
            ActionDescriptor(MacRemindersListDueTodayArgs.self, name: "mac_reminders_list_due_today",
                run: MacRemindersListDueTodayArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    List Mac Reminders in two named parts: today (due in the local day, earliest first) and overdue (due before today, oldest \
                    first). Each has its full count, returned_count, reminders and has_more. Returns total and a summary naming both counts. \
                    Read-only; requires Reminders -> Read permission.
                    """
            ),
        ]
    }

    static func reminderWrites() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacRemindersCreateArgs.self, name: "mac_reminders_create",
                run: MacRemindersCreateArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write), makes: "reminderId",
                description: "Create a new reminder in the user's Mac Reminders via EventKit. Requires Reminders -> Write permission (off by default)."
            ),
            ActionDescriptor(MacRemindersListRenameArgs.self, name: "mac_reminders_list_rename",
                run: MacRemindersListRenameArgs.run,
                toolClass: .write, reach: .person, capabilities: [.safeRead, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: """
                    Rename exactly one Mac Reminders list via EventKit and read back its saved name. Matches names ignoring case and whitespace; \
                    emoji and variation selectors are significant. Refuses ambiguous or read-only lists and duplicate destination names. Requires \
                    Reminders → Write permission.
                    """
            ),
            ActionDescriptor(MacRemindersListCreateArgs.self, name: "mac_reminders_list_create",
                run: MacRemindersListCreateArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .safeRead, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: """
                    Create a Mac Reminders list via EventKit in the default reminder list's account and read back its saved name. Refuses duplicate \
                    names or an unavailable or read-only default list. Requires Reminders → Write permission.
                    """
            ),
            ActionDescriptor(MacRemindersUpdateArgs.self, name: "mac_reminders_update",
                run: MacRemindersUpdateArgs.run, toolClass: .write, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: """
                    Update exactly one Mac Reminder by id. Change only supplied title, notes or due_date; preserves its list and completion. \
                    Requires Reminders → Write permission.
                    """
            ),
            ActionDescriptor(MacRemindersCompleteArgs.self, name: "mac_reminders_complete",
                run: MacRemindersCompleteArgs.run, toolClass: .write, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: "Mark a Mac Reminder done by its title (or id from reminders.due_today). Requires Reminders → Write permission."
            ),
            ActionDescriptor(MacRemindersDeleteArgs.self, name: "mac_reminders_delete",
                run: MacRemindersDeleteArgs.run,
                toolClass: .destructive, reach: .person, capabilities: [.destructive, .filesystemDelete, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write), removes: "id",
                description: """
                    Delete exactly one Mac Reminder by id from reminders.create or reminders.due_today. Requires its observed title as a \
                    precondition; a changed reminder is not deleted. Requires Reminders → Write permission. Use only for an explicitly requested \
                    deletion.
                    """
            ),
        ]
    }
}
