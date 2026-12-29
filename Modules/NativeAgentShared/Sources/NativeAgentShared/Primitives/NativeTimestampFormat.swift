import Foundation
import Synchronization
// Blueprint: | `NativeTimestampFormat.swift` | Per-thread wire timestamp formats; the ISO instants the app and its services write are read digit by digit to the millisecond, and any other form by Foundation; explicit precision, UTC suffixes and calendar-day zones |

public enum NativeTimestampFormat {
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
        lazy var localISO = ISO8601DateFormatter()
        lazy var compact: DateFormatter = {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd'T'HHmmss"
            return formatter
        }()
    }

    private static let formatsKey = "NativeTimestampFormat.formats"
    private static let calendarDays = Mutex<[String: Date?]>([:])
    private static let instantOrDayPattern = try! NSRegularExpression(
        pattern: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}(?:T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:[0-9]{2}))?\z"#)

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
        let totalMicros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded(rounding))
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
        let base = unsafe String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
        let fraction = unsafe micros == 0 ? "" : String(format: ".%06d", micros)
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
        return unsafe String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public enum DateWord: String, CaseIterable, Sendable {
        case today, tomorrow, yesterday
        case thisWeek = "this week"
        case nextWeek = "next week"

        func window(now: Date, calendar: Calendar) -> DateInterval? {
            switch self {
            case .today: return calendar.dateInterval(of: .day, for: now)
            case .tomorrow, .yesterday:
                return calendar.date(byAdding: .day, value: self == .tomorrow ? 1 : -1, to: now)
                    .flatMap { calendar.dateInterval(of: .day, for: $0) }
            case .thisWeek: return calendar.dateInterval(of: .weekOfYear, for: now)
            case .nextWeek:
                return calendar.date(byAdding: .weekOfYear, value: 1, to: now)
                    .flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) }
            }
        }
    }

    public static func dateWordWindow(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let word = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return DateWord(rawValue: word)?.window(now: now, calendar: calendar)
    }

    public static func parseCalendarDay(_ text: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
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
        digits(text)?.date ?? formats.plainISO.date(from: text) ?? formats.fractionalISO.date(from: text)
    }

    public static func parsePlainISO8601(_ text: String) -> Date? {
        guard let read = digits(text) else { return formats.plainISO.date(from: text) }
        return read.isFractional ? nil : read.date
    }

    public static func parseISO8601(_ text: String, assuming timeZone: TimeZone) -> Date? {
        if let date = parseISO8601(text) { return date }
        let formatter = formats.localISO
        formatter.timeZone = timeZone
        let local = ISO8601DateFormatter.Options.withInternetDateTime.subtracting(.withTimeZone)
        for options in [local, local.union(.withFractionalSeconds)] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    public static func local(_ date: Date) -> String { zoned(date, in: .current) }

    public static func zoned(_ date: Date, in timeZone: TimeZone) -> String {
        let formatter = formats.zonedISO
        if formatter.timeZone != timeZone { formatter.timeZone = timeZone }
        return formatter.string(from: date)
    }

    public static func localInstant(_ text: String, in timeZone: TimeZone) -> String {
        guard text.hasSuffix("Z") || text.hasSuffix("+00:00") else { return text }
        return renderInstant(text, in: timeZone)
    }

    private static func renderInstant(_ text: String, in timeZone: TimeZone) -> String {
        guard let parts = text.wholeMatch(of: #/([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})/#),
              let second = parsePlainISO8601("\(parts.1)\(parts.3)") else { return text }
        let rendered = zoned(second, in: timeZone)
        guard let fraction = parts.2 else { return rendered }
        let offset = rendered.index(rendered.endIndex, offsetBy: rendered.hasSuffix("Z") ? -1 : -6)
        return "\(rendered[..<offset])\(fraction)\(rendered[offset...])"
    }

    private static func digits(_ text: String) -> (date: Date, isFractional: Bool)? {
        var text = text
        return text.withUTF8 { bytes -> (date: Date, isFractional: Bool)? in
            func number(_ at: Int, _ count: Int) -> Int? {
                var value = 0
                for index in at..<(at + count) {
                    let digit = unsafe Int(bytes[index]) &- 48
                    guard digit >= 0, digit <= 9 else { return nil }
                    value = value * 10 + digit
                }
                return value
            }
            guard (20...35).contains(bytes.count), unsafe bytes[4] == 45, unsafe bytes[7] == 45, unsafe bytes[10] == 84, unsafe bytes[13] == 58, unsafe bytes[16] == 58,
                  let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
                  let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2) else { return nil }
            var zone = 19, milliseconds = 0
            if unsafe bytes[zone] == 46 {
                zone += 1
                var scale = 100
                while zone < bytes.count, let digit = number(zone, 1) {
                    milliseconds += digit * scale
                    scale /= 10
                    zone += 1
                }
                guard (21...29).contains(zone) else { return nil }
            }
            var offset = 0
            if bytes.count == zone + 6, unsafe bytes[zone] == 43 || bytes[zone] == 45, unsafe bytes[zone + 3] == 58 {
                guard let hours = number(zone + 1, 2), let minutes = number(zone + 4, 2), hours <= 14, minutes <= 59 else { return nil }
                offset = unsafe (hours * 3_600 + minutes * 60) * (bytes[zone] == 43 ? 1 : -1)
            } else {
                guard bytes.count == zone + 1, unsafe bytes[zone] == 90 else { return nil }
            }
            guard year >= 1971, year <= 2199, month >= 1, month <= 12, hour <= 23, minute <= 59, second <= 59 else { return nil }
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            let daysInMonth = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
            guard day >= 1, day <= daysInMonth else { return nil }
            let shifted = month <= 2 ? year - 1 : year
            let era = shifted / 400, yearOfEra = shifted - era * 400
            let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
            let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
            let days = era * 146_097 + dayOfEra - 719_468
            let total = (days * 86_400 + hour * 3_600 + minute * 60 + second - offset) * 1_000 + milliseconds
            return (Date(timeIntervalSinceReferenceDate: Double(total) / 1_000.0 - 978_307_200.0), zone > 19)
        }
    }

    public static func plainZulu(_ date: Date) -> String {
        formats.plainISO.string(from: date)
    }

    public static func compactUTC(_ date: Date) -> String {
        compact(date, in: .gmt)
    }

    public static func compact(_ date: Date, in timeZone: TimeZone) -> String {
        let formatter = formats.compact
        formatter.timeZone = timeZone
        return formatter.string(from: date)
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
        digits(text)?.date ?? formats.fractionalISO.date(from: text) ?? formats.plainISO.date(from: text)
    }

    public static func parseOptionalISO8601FractionalFirst(_ text: String?) -> Date? {
        text.flatMap { parseISO8601FractionalFirst($0) }
    }

    public static func parseTrimmedISO8601FractionalFirst(_ text: String?) -> Date? {
        text.flatMap { parseISO8601FractionalFirst($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    public static func parseISO8601InstantOrUTCDay(_ text: String) -> Date? {
        let stamp = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(stamp.startIndex..<stamp.endIndex, in: stamp)
        guard instantOrDayPattern.firstMatch(in: stamp, range: range) != nil else { return nil }
        return parseISO8601FractionalFirst(stamp.utf8.count == 10 ? stamp + "T00:00:00Z" : stamp)
    }

    public static func fractionalUTCOffset(_ date: Date) -> String {
        fractionalZulu(date).replacingOccurrences(of: "Z", with: "+00:00")
    }

    public static func sixDigitUTCOffset(_ date: Date) -> String {
        formats.sixDigit.string(from: date)
    }
}
