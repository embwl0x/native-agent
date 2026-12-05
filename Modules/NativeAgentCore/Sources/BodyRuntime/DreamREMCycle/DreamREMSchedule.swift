import NativeAgentShared
import Foundation
// Blueprint: | `DreamREMSchedule.swift` | Project dream and REM due times in the local calendar |

public enum DreamREMSchedule {
    public static func localCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        return cal
    }

    public static func todayKey(
        now: Date = Date(),
        calendar: Calendar = localCalendar()
    ) -> String {
        NativeTimestampFormat.calendarDay(now, calendar: calendar)
    }


}


