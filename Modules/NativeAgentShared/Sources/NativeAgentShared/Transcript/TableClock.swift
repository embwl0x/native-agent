import Foundation
// Blueprint: | `TableClock.swift` | A table column's clock times: hours with AM or PM before or after them, or hours and minutes, as seconds into the day |

enum TableClock {
    static func times(_ cells: [String], blanks: [Bool]) -> [Double?]? {
        var times: [Double?] = []
        var halved: Bool?
        for (cell, blank) in zip(cells, blanks) {
            if blank { times.append(nil); continue }
            guard let time = Self.time(cell), halved == nil || halved == time.halved else { return nil }
            halved = time.halved
            times.append(time.seconds)
        }
        return times
    }

    private static let periods: [(String, Double)] = {
        let form = DateFormatter()
        form.locale = UserLocale.current
        let marks = [(form.amSymbol ?? "", 0.0), (form.pmSymbol ?? "", 12.0), ("am", 0.0), ("pm", 12.0)]
        return marks.filter { !$0.0.isEmpty }.map { (period($0.0), $0.1) }
    }()

    private static func period(_ text: String) -> String {
        text.lowercased().filter { !$0.isWhitespace && $0 != "." }
    }

    private static func time(_ cell: String) -> (seconds: Double, halved: Bool)? {
        var text = cell
        var half: Double?
        if cell.contains(where: \.isLetter) {
            let digits = cell.drop { !$0.isNumber }.prefix { $0.isNumber || $0 == ":" }
            let mark = period(String(cell[..<digits.startIndex] + cell[digits.endIndex...]))
            guard !mark.isEmpty, let hours = periods.first(where: { $0.0 == mark })?.1 else { return nil }
            text = String(digits)
            half = hours
        }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (half == nil ? 2...3 : 1...3).contains(parts.count), (1...2).contains(parts[0].count),
              parts.dropFirst().allSatisfy({ $0.count == 2 }), parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let numbers = parts.compactMap { Double($0) }
        guard numbers.count == parts.count, (half == nil ? 0...24 : 0...12).contains(numbers[0]),
              numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        let hour = half.map { numbers[0].truncatingRemainder(dividingBy: 12) + $0 } ?? numbers[0]
        let minutes = numbers.count > 1 ? numbers[1] : 0, seconds = numbers.count > 2 ? numbers[2] : 0
        return (hour * 3_600 + minutes * 60 + seconds, half != nil)
    }
}
