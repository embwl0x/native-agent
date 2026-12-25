import NativeAgentCore
// Blueprint: | `PersonalAppActions.swift` | Assemble personal app descriptors in their declared order |

enum PersonalAppActions {}

extension PersonalAppActions {
    static let personalAppActions = ([
        calendarReads().holding(.others("calendar")),
        reminderReads().holding(.others("reminders")),
        notificationActions().holding(.own),
        spotlightActions().holding(.others("files found")),
        contactReadsAndWrites().holding(.own),
        mailActions().holding(.own),
        calendarWrites().holding(.own),
        reminderWrites().holding(.own),
        contactDeletes().holding(.own)
    ] as [[ActionDescriptor]]).flatMap { $0 }
}
