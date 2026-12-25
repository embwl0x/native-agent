import Foundation
// Blueprint: | `TableColumn.swift` | What a transcript table's column holds, read once and kept apart: words, amounts whose marks read two ways, amounts with the unit they were written in, moments (years, dates or clock times, with how long until they come round again when they name no year or day) or ordinals, numbers that only give an order; and a unit (`TableUnit`): the words written before and after an amount, how much one of it is, and which other units it can share a scale with |

public enum TableColumn: Equatable, Sendable {
    case unresolvedAmount
    case words([String])
    case amounts([Double?], TableUnit)
    case moments([Double?], wraps: Double?)
    case ordinals([Double?])

    init(_ cells: [String], under header: String, skipping summaries: Set<Int> = []) {
        let blanks = cells.indices.map { summaries.contains($0) || TableAmount.isBlank(cells[$0]) }
        guard let start = blanks.firstIndex(of: false), cells[start].contains(where: \.isNumber) else {
            self = .words(cells)
            return
        }
        let digits = cells.map(Self.decimalDigits)
        if let times = TableClock.times(digits, blanks: blanks) { self = .moments(times, wraps: 86_400) }
        else if let read = TableAmount.column(digits, blanks: blanks, under: header) { self = read }
        else if let dates = TableDates.column(digits, blanks: blanks, first: digits[start]) { self = dates }
        else { self = .words(cells) }
    }

    private static func decimalDigits(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 >= 128 }) else { return text }
        var out = ""
        for scalar in text.folding(options: .widthInsensitive, locale: nil).unicodeScalars {
            out.unicodeScalars.append(scalar.decimalDigit)
        }
        return out
    }

    var numbers: [Double?]? {
        switch self {
        case .words, .unresolvedAmount: nil
        case .amounts(let numbers, _), .moments(let numbers, wraps: _), .ordinals(let numbers): numbers
        }
    }
}

extension Unicode.Scalar {
    var decimalDigit: Unicode.Scalar {
        guard !isASCII, properties.numericType == .decimal, let number = properties.numericValue else { return self }
        return Unicode.Scalar(48 + UInt8(number))
    }
}

public struct TableUnit: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case family(Int), word(String) }

    let kind: Kind
    let currency: String
    let before: String
    let after: String
    let size: Double

    var isPlain: Bool { currency.isEmpty && kind == .family(0) }

    func shares(_ other: TableUnit) -> Bool { kind == other.kind && currency == other.currency }

    func around(_ number: String) -> String {
        number.hasPrefix("-") ? "-" + before + number.dropFirst() + after : before + number + after
    }
}
