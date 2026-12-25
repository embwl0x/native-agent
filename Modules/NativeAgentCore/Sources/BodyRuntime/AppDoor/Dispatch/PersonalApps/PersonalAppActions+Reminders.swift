import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
import ProviderRouting
import DeskCore
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Reminders.swift` | Reminders schemas and dispatch bindings |

private struct MacRemindersQueryArgs: ForwardedIntegrationArgs {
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
    let wire: [String: JSONValue]
}

private struct MacRemindersReadArgs: ForwardedIntegrationArgs {
    static let idField = DoorFieldDescriptor.thing("id", PIMReminder.self, "The reminder, or its exact id.", required: true)
    static let doorFields = [idField]
    let wire: [String: JSONValue]
}

private struct MacRemindersListDueTodayArgs: ForwardedIntegrationArgs {
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("""
        Maximum reminders per part, independently (1-200, default 50). Counts and total include unreturned reminders.
        """), required: false)
    static let doorFields = [limitField]
    let wire: [String: JSONValue]
}

private struct MacRemindersCreateArgs: PersonalIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "Reminder title (required).", required: true)
    static let notesField = DoorFieldDescriptor.string("notes", "Optional notes.")
    static let dueDateField = DoorFieldDescriptor("due_date", ActionDescriptor.stringOrIntSchema("Optional due date: a local date word, ISO-8601, or epoch seconds."), required: false)
    static let listNameField = DoorFieldDescriptor.thing("list_name", PIMReminderList.self, "The list, or its name; left out, the default list.")
    static let doorFields = [titleField, notesField, dueDateField, listNameField]
    let title: String
    let notes: String?
    let dueDate: JSONValue?
    let listName: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.requiredString(Self.titleField)
        notes = try door.string(Self.notesField)
        dueDate = try door.value(Self.dueDateField)
        listName = try door.thingID(Self.listNameField)
    }

    var wire: [String: JSONValue] {
        [
            Self.titleField.name: .string(title),
            Self.notesField.name: notes.map(JSONValue.string),
            Self.dueDateField.name: dueDate,
            Self.listNameField.name: listName.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

private struct MacRemindersListRenameArgs: PersonalIntegrationArgs {
    static let listField = DoorFieldDescriptor.thing("list", PIMReminderList.self, "The list, or its exact name.", required: true)
    static let newNameField = DoorFieldDescriptor.string("new_name", "New nonempty, unique list name.", required: true)
    static let doorFields = [listField, newNameField]
    let list: String
    let newName: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        list = try door.requiredThing(Self.listField).id
        newName = try door.requiredString(Self.newNameField)
    }

    var wire: [String: JSONValue] {
        [
            Self.listField.name: .string(list),
            Self.newNameField.name: .string(newName),
        ]
    }
}

private struct MacRemindersListCreateArgs: ForwardedIntegrationArgs {
    static let nameField = DoorFieldDescriptor.string("name", "Nonempty, unique name for the new Reminders list.", required: true)
    static let doorFields = [nameField]
    let wire: [String: JSONValue]
}

private struct MacRemindersUpdateArgs: ForwardedIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "New nonempty title; omitted leaves it unchanged.")
    static let notesField = DoorFieldDescriptor.string("notes", "New notes; omitted leaves them unchanged. Use clear_fields to remove them.")
    static let dueDateField = DoorFieldDescriptor("due_date", ActionDescriptor.stringOrIntSchema("""
        New due date: a local date word, ISO-8601, local YYYY-MM-DD, or epoch seconds. Use clear_fields to remove it.
        """), required: false)
    static let clearFieldsField = DoorFieldDescriptor("clear_fields", ToolSchema.obj([("type", .string("array")), ("items", ToolSchema.enumStringSchema(["notes", "due_date"])),
        ("description", .string("Fields to clear: notes or due_date. Do not also supply a value for a cleared field."))]), required: false)
    static let doorFields = [MacRemindersReadArgs.idField, titleField, notesField, dueDateField, clearFieldsField]
    let wire: [String: JSONValue]
}

private struct MacRemindersCompleteArgs: ForwardedIntegrationArgs {
    static let titleField = DoorFieldDescriptor.string("title", "The reminder's exact title (case aside).")
    static let idField = DoorFieldDescriptor.thing("id", PIMReminder.self, "The reminder, or its id, when known.")
    static let doorFields = [titleField, idField]
    let wire: [String: JSONValue]
}

extension PersonalAppActions {
    static func reminderReads() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacRemindersQueryArgs.self, name: "mac_reminders_query", answers: RemindersAnswer.self,
                run: MacRemindersQueryArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    Search reminder titles and notes, including undated tasks. Open by default. Requires Reminders Read. \
                    Continue with next_offset and the same filters.
                    """
            ),
            ActionDescriptor(EmptyPersonalIntegrationArgs.self, name: "mac_reminders_lists", answers: ReminderListsAnswer.self,
                run: EmptyPersonalIntegrationArgs.run, toolClass: .read, reach: .person, capabilities: [.toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    List every Mac Reminders list with how many reminders are still open in it. Read-only; requires \
                    Reminders → Read permission.
                    """
            ),
            ActionDescriptor(MacRemindersReadArgs.self, name: "mac_reminders_read", answers: PIMReminder.self,
                run: MacRemindersReadArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    Read a reminder; exactly one, whatever its due date or completion, with its full notes. Read-only; requires Reminders → Read permission.
                    """
            ),
            ActionDescriptor(MacRemindersListDueTodayArgs.self, name: "mac_reminders_list_due_today", answers: RemindersDueAnswer.self,
                run: MacRemindersListDueTodayArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .read),
                description: """
                    Reminders Read. Today and earlier days (overdue), oldest first. A past time today marks overdue within today.
                    """
            ),
        ]
    }

    static func reminderWrites() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacRemindersCreateArgs.self, name: "mac_reminders_create", answers: PIMReminder.self,
                run: MacRemindersCreateArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write), thing: .makes,
                description: "Add a reminder; in the user's Mac Reminders, via EventKit. Requires Reminders -> Write permission (off by default)."
            ),
            ActionDescriptor(MacRemindersListRenameArgs.self, name: "mac_reminders_list_rename", answers: PIMReminderList.self,
                run: MacRemindersListRenameArgs.run,
                toolClass: .write, reach: .person, capabilities: [.safeRead, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: """
                    Rename a reminder list; exactly one, via EventKit, and read back its saved name. Matches names ignoring case and whitespace; \
                    emoji and variation selectors are significant. Refuses ambiguous or read-only lists and duplicate destination names. Requires \
                    Reminders → Write permission.
                    """
            ),
            ActionDescriptor(MacRemindersListCreateArgs.self, name: "mac_reminders_list_create", answers: PIMReminderList.self,
                run: MacRemindersListCreateArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .safeRead, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: """
                    Make a reminder list; via EventKit in the default reminder list's account and read back its saved name. Refuses duplicate \
                    names or an unavailable or read-only default list. Requires Reminders → Write permission.
                    """
            ),
            ActionDescriptor(MacRemindersUpdateArgs.self, name: "mac_reminders_update", answers: PIMReminder.self,
                run: MacRemindersUpdateArgs.run, toolClass: .write, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: """
                    Change a reminder; exactly one. Change only supplied title, notes or due_date; preserves its list and completion. \
                    Requires Reminders → Write permission.
                    """
            ),
            ActionDescriptor(MacRemindersCompleteArgs.self, name: "mac_reminders_complete", answers: PIMReminder.self,
                run: MacRemindersCompleteArgs.run, toolClass: .write, reach: .person,
                macIntegration: .init(MacIntegrationID.reminders, .write),
                description: "Mark a reminder done; by its title, or the reminder itself. Requires Reminders → Write permission."
            ),
            ActionDescriptor(MacRemindersReadArgs.self, name: "mac_reminders_delete", answers: ReceiptAnswer.self,
                run: MacRemindersReadArgs.run,
                toolClass: .destructive, reach: .person, capabilities: [.destructive, .filesystemDelete, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.reminders, .write), thing: .removes,
                description: """
                    Delete a reminder; exactly one. Given the reminder itself, one whose title has changed since is not deleted. Requires \
                    Reminders → Write permission.
                    """
            ),
        ]
    }
}
