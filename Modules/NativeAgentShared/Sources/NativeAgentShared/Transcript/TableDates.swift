import Foundation
import Synchronization
// Blueprint: | `TableDates.swift` | A table column's dates, read when one form fits the whole column, the user's own order of day and month deciding only where both fit, with the length of the year they come round in when that form names none |

enum TableDates {
    static let months: Set<String> = {
        var calendar = Calendar.current
        calendar.locale = UserLocale.current
        let full = calendar.monthSymbols + calendar.standaloneMonthSymbols
        let short = calendar.shortMonthSymbols + calendar.shortStandaloneMonthSymbols
        return Set((full + short).map { $0.lowercased() })
    }()

    private static let cache = Mutex<(locale: Locale, forms: [DateFormatter])?>(nil)

    private static var forms: [DateFormatter] {
        let locale = UserLocale.current
        return cache.withLock { entry in
            if let entry, entry.locale == locale { return entry.forms }
            let forms = formats(locale)
            entry = (locale, forms)
            return forms
        }
    }

    private static func formats(_ locale: Locale) -> [DateFormatter] {
        let order = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: locale) ?? "M/d"
        let monthFirst = order.firstIndex(of: "M").flatMap { month in order.firstIndex(of: "d").map { month < $0 } } ?? true
        let own = monthFirst ? ["M/d", "d/M"] : ["d/M", "M/d"]
        let numeric = [("/", own), ("-", own), (".", own)].flatMap { mark, days in
            days.flatMap { [$0 + "/yyyy", $0 + "/yy"] }.map { $0.replacingOccurrences(of: "/", with: mark) }
        }
        let patterns = ["yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy/MM/dd", "yyyy-MM",
                        "MMM d, yyyy", "MMMM d, yyyy", "d MMM yyyy", "d MMMM yyyy", "MMM d", "MMMM d", "d MMM", "d MMMM", "MMM yyyy", "MMMM yyyy",
                        "EEE, MMM d", "EEE MMM d", "EEEE, MMMM d", "EEE, MMM d, yyyy", "EEEE, MMMM d, yyyy", "MMM d, h:mm a", "MMM d, HH:mm",
                        "MMM d, yyyy, h:mm a", "MMM d, yyyy h:mm a"]
            + numeric + own
        func formatter(_ language: Locale, _ pattern: String) -> DateFormatter {
            let form = DateFormatter()
            form.locale = language
            form.timeZone = .gmt
            form.isLenient = false
            form.dateFormat = pattern
            return form
        }
        let templates = ["yMdjm", "dMMM", "dMMMM", "dMMMy", "dMMMMy", "MMMMy", "MMMy", "EEEdMMM", "EEEEdMMMM",
                         "EEEdMMMy", "EEEEdMMMMy", "dMMMjm", "dMMMyjm", "dMMMMyjm"]
        let local = templates.compactMap { DateFormatter.dateFormat(fromTemplate: $0, options: 0, locale: locale) }
        let named = ["d MMM", "d MMMM", "d MMM yyyy", "d MMMM yyyy", "MMM yyyy", "MMMM yyyy"]
        var seen = Set<String>()
        let localized = (local + named).filter { seen.insert($0).inserted }
        let fixed = Locale(identifier: "en_US_POSIX")
        return localized.map { formatter(locale, $0) } + patterns.map { formatter(fixed, $0) }
    }

    static func column(_ cells: [String], blanks: [Bool], first: String) -> TableColumn? {
        for form in forms where matches(first, form.dateFormat) && form.date(from: first) != nil {
            var moments: [Double?] = []
            for (cell, blank) in zip(cells, blanks) {
                if blank { moments.append(nil); continue }
                guard matches(cell, form.dateFormat), let date = form.date(from: cell) else { break }
                moments.append(date.timeIntervalSinceReferenceDate)
            }
            guard moments.count == cells.count else { continue }
            return .moments(moments, wraps: form.dateFormat.contains("y") ? nil : 366 * 86_400)
        }
        return nil
    }

    private static func matches(_ cell: String, _ pattern: String) -> Bool {
        if pattern.contains("m"), !pattern.hasPrefix("yyyy"), !pattern.contains("MMM") {
            return cell.contains(":")
        }
        if pattern.contains("MMM") || pattern.contains("LLL") || pattern.contains(where: { !$0.isASCII && $0.isLetter }) {
            return cell.contains(where: \.isLetter)
        }
        if pattern.hasPrefix("yyyy") {
            return cell.prefix(4).count == 4 && cell.prefix(4).allSatisfy(\.isNumber) && cell.dropFirst(4).first == pattern.dropFirst(4).first
        }
        guard let mark = pattern.dropFirst().first else { return false }
        let fields = cell.split(separator: mark, omittingEmptySubsequences: false)
        guard fields.count == (pattern.contains("y") ? 3 : 2), fields.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              fields.prefix(2).allSatisfy({ (1...2).contains($0.count) }) else { return false }
        return fields.count == 2 || fields[2].count == (pattern.hasSuffix("yyyy") ? 4 : 2)
    }
}
