// Blueprint: | `PersonalAppActions.swift` | Assemble personal app descriptors in their declared order |

enum PersonalAppActions {}

extension PersonalAppActions {
    static let personalAppActions: [ActionDescriptor] =
        calendarReads() +
        reminderReads() +
        notificationActions() +
        spotlightActions() +
        contactReadsAndWrites() +
        mailActions() +
        calendarWrites() +
        reminderWrites() +
        contactDeletes()
}
