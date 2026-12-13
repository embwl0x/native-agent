import Foundation
import PersistenceCore
// Blueprint: | `ClockReply.swift` | Clock response, time zone and UTC offset projection |

package struct ClockReply {
    let now: Date
    let zone: TimeZone
    let zoneName: String

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    package static func read(_ input: [String: JSONValue], project: (ClockReply) -> JSONValue) -> JSONValue {
        var tzName = input["timezone"]?.stringValue ?? ""
        if tzName.isEmpty { tzName = (input["tz"]?.stringValue ?? "") }
        tzName = tzName.trimmingCharacters(in: .whitespacesAndNewlines)

        let tz: TimeZone
        if !tzName.isEmpty {
            guard let z = TimeZone(identifier: tzName) else {
                return FileSystemActions.errResult(
                    "unknown timezone: \(tzName)", code: "bad_input")
            }
            tz = z
        } else {
            tz = TimeZone.current
            tzName = tz.abbreviation() ?? tz.identifier
            if tzName.isEmpty { tzName = "local" }
        }

        return project(ClockReply(now: Date(), zone: tz, zoneName: tzName))
    }

    package var chat: JSONValue {
        let tz = zone, cal = calendar
        let comps = cal.dateComponents([.weekday], from: now)
        let local = ISO8601DateFormatter()
        local.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        local.timeZone = tz
        let human = DateFormatter()
        human.dateStyle = .full
        human.timeStyle = .medium
        human.timeZone = tz
        return .object([
            "status": .string("ok"),
            "iso_local": .string(local.string(from: now)),
            "epoch_seconds": .int(Int64(now.timeIntervalSince1970)),
            "weekday": .string(weekdayName(comps.weekday ?? 1)),
            "day_of_year": .int(Int64(cal.ordinality(of: .day, in: .year, for: now) ?? 0)),
            "human": .string(human.string(from: now)),
            "timezone": .string(tz.identifier),
            "timezone_offset_seconds": .int(Int64(tz.secondsFromGMT(for: now))),
        ])
    }

    package var local: JSONValue {
        let tz = zone, tzName = zoneName, cal = calendar
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: now)
        let isoLocal = isoFormat(now, tz: tz)
        let isoUTC = isoFormat(now, tz: TimeZone(identifier: "UTC")!)

        let offsetSecs = tz.secondsFromGMT(for: now)
        let utcOffset = formatUTCOffset(offsetSecs)

        let y = comps.year ?? 0, mo = comps.month ?? 0, d = comps.day ?? 0
        let h = comps.hour ?? 0, mi = comps.minute ?? 0, s = comps.second ?? 0
        let dateStr = String(format: "%04d-%02d-%02d", y, mo, d)
        let timeStr = String(format: "%02d:%02d:%02d", h, mi, s)
        let dayOfWeek = weekdayName(comps.weekday ?? 1)

        return .object([
            "ok": .bool(true),
            "iso": .string(isoLocal),
            "status": .string("ok"),
            "utcIso": .string(isoUTC),
            "timezone": .string(tzName),
            "utcOffset": .string(utcOffset),
            "epochSeconds": .int(Int64(now.timeIntervalSince1970)),
            "date": .string(dateStr),
            "time": .string(timeStr),
            "dayOfWeek": .string(dayOfWeek),
        ])
    }
}


private func isoFormat(_ date: Date, tz: TimeZone) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    let c = cal.dateComponents(
        [.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
    let micros = (c.nanosecond ?? 0) / 1000
    let base = String(format: "%04d-%02d-%02dT%02d:%02d:%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    let frac = micros == 0 ? "" : String(format: ".%06d", micros)
    let offset = isoOffset(tz.secondsFromGMT(for: date))
    return base + frac + offset
}

private func isoOffset(_ seconds: Int) -> String {
    let sign = seconds < 0 ? "-" : "+"
    let abs = Swift.abs(seconds)
    let h = abs / 3600
    let m = (abs % 3600) / 60
    return String(format: "%@%02d:%02d", sign, h, m)
}

private func formatUTCOffset(_ seconds: Int) -> String {
    let sign = seconds < 0 ? "-" : "+"
    let abs = Swift.abs(seconds)
    let h = abs / 3600
    let m = (abs % 3600) / 60
    return String(format: "%@%02d%02d", sign, h, m)
}

private func weekdayName(_ weekday: Int) -> String {
    let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    let idx = weekday - 1
    return (idx >= 0 && idx < names.count) ? names[idx] : "Sunday"
}
