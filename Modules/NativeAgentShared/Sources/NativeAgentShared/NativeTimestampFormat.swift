import Foundation
import Synchronization
// Blueprint: | `NativeTimestampFormat.swift` | Per-thread wire timestamp formats and Foundation parsers; explicit precision, UTC suffixes and calendar-day zones |

/// Existing wire formats stay distinct: changing precision or the UTC suffix can change stored bytes even when the represented instant is the same.
public enum NativeTimestampFormat {
    /// One set of formatters per thread. Every part of the app parses and writes timestamps (records, transcripts, traces, memory rows), and a
    /// formatter is not safe to share without a lock they would all queue on. A formatter here is only ever used by the thread that holds it,
    /// inside one synchronous call, so nothing is shared and nothing waits.
    private final class Formats {
        lazy var plainISO = ISO8601DateFormatter()
        lazy var zonedISO = ISO8601DateFormatter()
        lazy var fractionalISO: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        lazy var basicZulu: DateFormatter = {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .iso8601)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
            return formatter
        }()
        lazy var calendarDay: DateFormatter = {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = .autoupdatingCurrent
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter
        }()
        lazy var sixDigit: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS'+00:00'"
            return formatter
        }()
        lazy var compactUTC: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss"
            return formatter
        }()
    }

    private static let formatsKey = "NativeTimestampFormat.formats"
    private static let fractionalFirstDates = Mutex<[String: Date?]>([:])
    private static let calendarDays = Mutex<[String: Date?]>([:])

    private static var formats: Formats {
        let storage = Thread.current.threadDictionary
        if let held = storage[formatsKey] as? Formats { return held }
        let made = Formats()
        storage[formatsKey] = made
        return made
    }

    public static func flooredOptionalMicrosecondUTCOffset(_ date: Date) -> String {
        microsecondUTCOffset(date, rounding: .down)
    }

    public static func microsecondUTCOffset(_ date: Date, rounding: FloatingPointRoundingRule) -> String {
        // The whole-second component and the micros are derived from ONE rounded value so they can never disagree at a boundary.
        let totalMicros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded(rounding))
        // Floor pre-epoch seconds so the microsecond remainder stays in 0..<1e6.
        var wholeSeconds = totalMicros / 1_000_000
        var micros = Int(totalMicros % 1_000_000)
        if micros < 0 {
            micros += 1_000_000
            wholeSeconds -= 1
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let secondsDate = Date(timeIntervalSince1970: TimeInterval(wholeSeconds))
        let c = cal.dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: secondsDate
        )
        let base = String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
        let fraction = micros == 0 ? "" : String(format: ".%06d", micros)
        return base + fraction + "+00:00"
    }

    public static func calendarDay(_ date: Date) -> String {
        calendarDay(date, timeZone: .autoupdatingCurrent)
    }

    public static func calendarDay(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = formats.calendarDay
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    public static func calendarDay(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func dateWordWindow(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch word {
        case "today": return calendar.dateInterval(of: .day, for: now)
        case "tomorrow", "yesterday":
            return calendar.date(byAdding: .day, value: word == "tomorrow" ? 1 : -1, to: now)
                .flatMap { calendar.dateInterval(of: .day, for: $0) }
        case "this week": return calendar.dateInterval(of: .weekOfYear, for: now)
        case "next week":
            return calendar.date(byAdding: .weekOfYear, value: 1, to: now)
                .flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
        default: return nil
        }
    }

    public static func parseCalendarDay(_ text: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        // A day's start depends on its zone: the zone is part of what was parsed.
        let key = timeZone.identifier + "|" + text
        if let known = calendarDays.withLock({ $0[key] }) { return known }
        let formatter = formats.calendarDay
        formatter.timeZone = timeZone
        let date = formatter.date(from: text)
        calendarDays.withLock { days in
            if days.count >= 4_096 { days.removeAll(keepingCapacity: true) }
            days.updateValue(date, forKey: key)
        }
        return date
    }

    public static func parseISO8601(_ text: String) -> Date? {
        zulu(text, fractional: false) ?? zulu(text, fractional: true)
            ?? formats.plainISO.date(from: text) ?? formats.fractionalISO.date(from: text)
    }

    public static func parsePlainISO8601(_ text: String) -> Date? {
        zulu(text, fractional: false) ?? formats.plainISO.date(from: text)
    }

    public static func localInstant(_ text: String, in timeZone: TimeZone) -> String {
        guard text.hasSuffix("Z") || text.hasSuffix("+00:00") else { return text }
        return renderInstant(text, in: timeZone)
    }

    private static func renderInstant(_ text: String, in timeZone: TimeZone) -> String {
        guard let parts = text.wholeMatch(of: #/([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})/#),
              let second = parsePlainISO8601("\(parts.1)\(parts.3)") else { return text }
        let formatter = formats.zonedISO
        if formatter.timeZone != timeZone { formatter.timeZone = timeZone }
        let rendered = formatter.string(from: second)
        guard let fraction = parts.2 else { return rendered }
        let offset = rendered.index(rendered.endIndex, offsetBy: rendered.hasSuffix("Z") ? -1 : -6)
        return "\(rendered[..<offset])\(fraction)\(rendered[offset...])"
    }

    /// The two shapes this app itself writes, read without Foundation's date parser: exactly `YYYY-MM-DDTHH:MM:SSZ`, or with `.fff` before
    /// the `Z`, years 1970 to 2199, every field in range. Anything else returns nil and the caller asks the formatter, so nothing reads
    /// differently. The formatter parses through ICU under a lock of its own, about a thousand times slower, and a turn reads a few thousand
    /// stored timestamps before its first word. The result is bit-identical to the formatter's for every accepted shape.
    private static func zulu(_ text: String, fractional: Bool) -> Date? {
        var text = text
        return text.withUTF8 { bytes -> Date? in
            func number(_ at: Int, _ count: Int) -> Int? {
                var value = 0
                for index in at..<(at + count) {
                    let digit = Int(bytes[index]) &- 48
                    guard digit >= 0, digit <= 9 else { return nil }
                    value = value * 10 + digit
                }
                return value
            }
            guard bytes.count == (fractional ? 24 : 20), bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
                  bytes[bytes.count - 1] == 90,
                  let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
                  let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2) else { return nil }
            var milliseconds = 0
            if fractional {
                guard bytes[19] == 46, let fraction = number(20, 3) else { return nil }
                milliseconds = fraction
            }
            guard year >= 1970, year <= 2199, month >= 1, month <= 12, hour <= 23, minute <= 59, second <= 59 else { return nil }
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            let daysInMonth = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
            guard day >= 1, day <= daysInMonth else { return nil }
            // Days since 1970-01-01 in the proleptic Gregorian calendar (the civil-days algorithm).
            let shifted = month <= 2 ? year - 1 : year
            let era = shifted / 400, yearOfEra = shifted - era * 400
            let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
            let days = era * 146_097 + dayOfEra - 719_468
            let total = (days * 86_400 + hour * 3_600 + minute * 60 + second) * 1_000 + milliseconds
            // The same arithmetic Foundation ends with (milliseconds over a thousand, less the reference date), so the bits are the same.
            return Date(timeIntervalSinceReferenceDate: Double(total) / 1_000.0 - 978_307_200.0)
        }
    }
    public static func plainZulu(_ date: Date) -> String {
        formats.plainISO.string(from: date)
    }

    public static func compactUTC(_ date: Date) -> String {
        formats.compactUTC.string(from: date)
    }

    public static func basicZulu(_ date: Date) -> String {
        formats.basicZulu.string(from: date)
    }

    public static func parseBasicZulu(_ text: String) -> Date? {
        formats.basicZulu.date(from: text)
    }
    public static func fractionalZulu(_ date: Date) -> String {
        formats.fractionalISO.string(from: date)
    }

    public static func parseISO8601FractionalFirst(_ text: String) -> Date? {
        // Stored rows repeat the same stamps on every read: each distinct string is parsed once. The lock covers only the lookup and the store.
        if let known = fractionalFirstDates.withLock({ $0[text] }) { return known }
        let date = zulu(text, fractional: true) ?? zulu(text, fractional: false)
            ?? formats.fractionalISO.date(from: text) ?? formats.plainISO.date(from: text)
        fractionalFirstDates.withLock { dates in
            if dates.count >= 4_096 { dates.removeAll(keepingCapacity: true) }
            dates.updateValue(date, forKey: text)
        }
        return date
    }

    public static func parseOptionalISO8601FractionalFirst(_ text: String?) -> Date? {
        text.flatMap { parseISO8601FractionalFirst($0) }
    }

    public static func parseTrimmedISO8601FractionalFirst(_ text: String?) -> Date? {
        text.flatMap { parseISO8601FractionalFirst($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    public static func fractionalUTCOffset(_ date: Date) -> String {
        fractionalZulu(date).replacingOccurrences(of: "Z", with: "+00:00")
    }

    public static func sixDigitUTCOffset(_ date: Date) -> String {
        formats.sixDigit.string(from: date)
    }
}
