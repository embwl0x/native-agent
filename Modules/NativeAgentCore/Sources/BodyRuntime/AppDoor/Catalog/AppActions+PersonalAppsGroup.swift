import PersistenceCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+PersonalAppsGroup.swift` | PersonalApps action declarations |

extension AppActions {
    static func personalAppsGroup() throws -> [AppAction] {
        try [
        .fold("mail_save_attachment", "mail", ways: [
            .init("", ["message_id", "index"]), .init("", ["message_id", "filename"]),
            .init("", ["name", "index"]), .init("", ["name", "filename"])]),
        .fold("mac_calendar_list_upcoming", "calendar", read: true),
        .fold("mac_calendar_calendars", "calendar", read: true),
        .fold("mac_calendar_free_busy", "calendar", read: true),
        .fold("mac_calendar_create_event", "calendar"),
        .fold("mac_calendar_modify_event", "calendar",
              ways: DoorActionArguments.Way.each("title", "start", "end", "notes", "location", "clear_fields")),
        .fold("mac_calendar_delete_event", "calendar", irreversible: true),
        .fold("mac_reminders_list_due_today", "reminders", "Read reminders due today; overdue as a separate part, each counted and capped independently",
            read: true),
        .fold("mac_reminders_query", "reminders", read: true),
        .fold("mac_reminders_lists", "reminders", "List the reminder lists; every one with its open count", read: true),
        .fold("mac_reminders_read", "reminders", read: true),
        .fold("mac_reminders_create", "reminders"),
        .fold("mac_reminders_list_rename", "reminders"),
        .fold("mac_reminders_list_create", "reminders"),
        .fold("mac_reminders_update", "reminders", ways: DoorActionArguments.Way.each("title", "notes", "due_date", "clear_fields")),
        .fold("mac_reminders_complete", "reminders", ways: DoorActionArguments.Way.each("id", "title")),
        .fold("mac_reminders_delete", "reminders", irreversible: true),
        .fold("contacts_search", "contacts", read: true),
        .fold("contacts_create_or_update", "contacts"),
        .fold("contacts_delete", "contacts", irreversible: true),
        .fold("mac_notify", "notifications"),
        .fold("mobile_notify", "notifications"),
        .fold("phone_request", "pairing"),
        .fold("phone_request", "pairing", id: "phone.location",
              "Ask the iPhone where it is; when a fresh location is needed. Read home first for its last-reported senses and their ages.", [],
              input: ["kind": .string("location.current"), "wait_seconds": .int(90)], read: true,
              brief: "Read home first. Ask the phone only for a fresh location"),
        ]
    }
}
