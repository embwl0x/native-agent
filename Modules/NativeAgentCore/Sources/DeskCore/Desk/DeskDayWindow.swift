import Foundation
// Blueprint: | `DeskDayWindow.swift` | `DeskDayWindow`: the two-hour window of a Desk day, its key and its end |

public enum DeskDayWindow {
    public static func key(_ date: Date) -> String {
        "\(DeskClock.dayStamp(date))-b\(Int(date.timeIntervalSince(dayStart(date)) / 7200))"
    }

    public static func end(_ date: Date) -> Date {
        let start = dayStart(date)
        return start.addingTimeInterval(Double(Int(date.timeIntervalSince(start) / 7200) + 1) * 7200)
    }

    private static func dayStart(_ date: Date) -> Date {
        DeskClock.parseDay(DeskClock.dayStamp(date)) ?? date
    }
}
