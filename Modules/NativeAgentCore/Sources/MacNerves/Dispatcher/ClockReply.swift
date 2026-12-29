import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ClockReply.swift` | Clock response, time zone and UTC offset projection |

package struct ClockReading: DoorAnswer {
    package let isoLocal: String
    package let epochSeconds: Int64
    package let weekday: String
    package let dayOfYear: Int
    package let human: String
    package let timezone: String
    package let timezoneOffsetSeconds: Int
}

package struct ClockReply {
    let now: Date
    let zone: TimeZone
    let zoneName: String

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    package static func read(_ input: [String: JSONValue], project: (ClockReply) throws -> JSONValue) rethrows -> JSONValue {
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

        return try project(ClockReply(now: Date(), zone: tz, zoneName: tzName))
    }

    package var chat: ClockReading {
        let tz = zone, cal = calendar
        let comps = cal.dateComponents([.weekday], from: now)
        let human = DateFormatter()
        human.dateStyle = .full
        human.timeStyle = .medium
        human.timeZone = tz
        return ClockReading(isoLocal: NativeTimestampFormat.localInstant(NativeTimestampFormat.fractionalZulu(now), in: tz),
            epochSeconds: Int64(now.timeIntervalSince1970), weekday: weekdayName(comps.weekday ?? 1),
            dayOfYear: cal.ordinality(of: .day, in: .year, for: now) ?? 0, human: human.string(from: now), timezone: tz.identifier,
            timezoneOffsetSeconds: tz.secondsFromGMT(for: now))
    }

    package var local: JSONValue {
        let tz = zone, tzName = zoneName, cal = calendar
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: now)
        let isoLocal = isoFormat(now, tz: tz)
        let isoUTC = isoFormat(now, tz: TimeZone(identifier: "UTC")!)

        let offsetSecs = tz.secondsFromGMT(for: now)
        let utcOffset = isoOffset(offsetSecs, separator: "")

        let y = comps.year ?? 0, mo = comps.month ?? 0, d = comps.day ?? 0
        let h = comps.hour ?? 0, mi = comps.minute ?? 0, s = comps.second ?? 0
        let dateStr = unsafe String(format: "%04d-%02d-%02d", y, mo, d)
        let timeStr = unsafe String(format: "%02d:%02d:%02d", h, mi, s)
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
    let base = unsafe String(format: "%04d-%02d-%02dT%02d:%02d:%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    let frac = unsafe micros == 0 ? "" : String(format: ".%06d", micros)
    let offset = isoOffset(tz.secondsFromGMT(for: date))
    return base + frac + offset
}

private func isoOffset(_ seconds: Int, separator: String = ":") -> String {
    let sign = seconds < 0 ? "-" : "+"
    let magnitude = abs(seconds)
    return unsafe String(format: "%@%02d%@%02d", sign, magnitude / 3600, separator, magnitude % 3600 / 60)
}

private func weekdayName(_ weekday: Int) -> String {
    let names = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    let idx = weekday - 1
    return (idx >= 0 && idx < names.count) ? names[idx] : "Sunday"
}
