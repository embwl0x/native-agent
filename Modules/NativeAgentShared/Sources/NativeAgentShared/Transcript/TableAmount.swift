import Foundation
// Blueprint: | `TableAmount.swift` | A table column of numbers read whole: which mark groups and which is the decimal, and one unit, the device's grouping mark resolving a tie, a doubtful scale giving only an order when both readings agree on it, each decided once from every cell and from the unit its header writes, a unit's case kept (a metre is never a million, a bit never a byte), the axis taking its words from the one greatest cell; numbers that only give an order (a place, what the header calls an identifier, a version or a phone, and any whose unit is in doubt, a bare one beside others with a unit too) are ordinals, and bare whole numbers from 1900 to 2100 are years |

enum TableAmount {
    private static let blankWords: Set<String> = ["", "-", "–", "—", "…", "?", "n/a", "na", "tbd"]
    private static let money = 1
    private static let bytes: [String: Double] = [
        "B": 1, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12, "KiB": 1_024, "MiB": 1_048_576, "GiB": 1_073_741_824, "TiB": 1_099_511_627_776,
    ]
    private static let families: [[String: Double]] = [
        ["": 1, "k": 1e3, "K": 1e3, "M": 1e6, "mn": 1e6, "B": 1e9, "bn": 1e9, "T": 1e12, "tn": 1e12],
        ["": 1, "k": 1e3, "m": 1e6, "mm": 1e6, "mn": 1e6, "b": 1e9, "bn": 1e9, "t": 1e12, "tn": 1e12],
        ["k": 1e3, "m": 1e6, "b": 1e9],
        bytes,
        ["b": 1, "kb": 1e3, "Kb": 1e3, "Mb": 1e6, "Gb": 1e9, "Tb": 1e12],
        ["kb": 1e3, "mb": 1e6, "gb": 1e9, "tb": 1e12],
        ["mm": 1e-3, "cm": 1e-2, "m": 1, "km": 1e3],
        ["ns": 1e-9, "µs": 1e-6, "μs": 1e-6, "us": 1e-6, "ms": 1e-3, "s": 1, "sec": 1, "secs": 1, "m": 60, "min": 60, "mins": 60,
         "h": 3_600, "hr": 3_600, "hrs": 3_600, "d": 86_400, "day": 86_400, "days": 86_400],
    ]
    private static let loose: [[String: Double]] = [families[money], ["": 1, "%": 1], Dictionary(bytes.map { ($0.key.lowercased(), $0.value) }) { first, _ in first },
                                families[families.count - 1]]
    private static let places: Set<String> = ["st", "nd", "rd", "th"]
    private static let currencies = Set(Locale.commonISOCurrencyCodes)
    private static let ids: Set<String> = [
        "#", "id", "ids", "no", "nr", "rank", "place", "position", "row", "line", "page", "index", "step", "round", "year", "yr", "season", "pr",
        "issue", "ticket", "version", "ver", "release", "build", "port", "zip", "code", "phone", "mobile", "tel", "telephone", "fax", "offset",
    ]
    private static let idEndings: Set<String> = ["#", "id", "no", "number", "rank", "index", "version", "code", "phone", "mobile", "offset"]
    private static let measuring: Set<String> = ["of", "per", "to", "by"]

    static func isBlank(_ cell: String) -> Bool { blankWords.contains(cell.lowercased()) }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "#") }.map(String.init)
    }

    private struct Written {
        var digits = ""
        var negative = false
        var ranked = false
        var unit = ""
        var currency = ""
        var before = ""
        var after = ""
    }

    static func column(_ cells: [String], blanks: [Bool], under header: String) -> TableColumn? {
        let read = zip(cells, blanks).map { $1 ? nil : written($0) }, given = read.compactMap(\.self)
        guard given.count == blanks.count(where: { !$0 }) else { return nil }
        var agreed: [Double?]?, doubtful = false
        for decimal: Character in [".", ","] {
            var numbers: [Double?] = []
            for cell in read {
                guard let cell else { numbers.append(nil); continue }
                guard let value = number(cell.digits, decimal: decimal), value.isFinite else { break }
                numbers.append(cell.negative ? -value : value)
            }
            guard numbers.count == cells.count else { continue }
            if let previous = agreed, previous != numbers {
                let grouping = Locale.current.groupingSeparator
                let comma = given.contains { $0.digits.contains(",") }
                let point = given.contains { $0.digits.contains(".") }
                guard comma != point else { return .unresolvedAmount }
                let mark: Character = comma ? "," : "."
                if grouping == String(mark) {
                    if point { agreed = numbers }
                } else {
                    guard given.allSatisfy({ $0.digits.contains(mark) }) else { return .unresolvedAmount }
                    if comma { agreed = numbers }
                    doubtful = true
                }
                break
            }
            agreed = numbers
        }
        guard let numbers = agreed else { return nil }
        if given.contains(where: { $0.ranked || places.contains($0.unit.lowercased()) }) { return .ordinals(numbers) }

        let bare = given.allSatisfy { $0.unit.isEmpty && $0.currency.isEmpty }
        let head = headed(header).flatMap { $0.known || bare ? $0 : nil }
        if bare, head?.known != true {
            if zip(read, numbers).allSatisfy({ $1 == nil || $0?.digits.count == 4 && (1900.0...2100.0).contains($1 ?? 0) }) { return .moments(numbers, wraps: nil) }
            if isIdentifier(header, numbers) { return .ordinals(numbers) }
        }
        let paid = Set(given.map { $0.currency.isEmpty ? head?.unit.currency ?? "" : $0.currency })
        func own(_ written: Written) -> String {
            let unit = written.unit.isEmpty ? head?.unit.unit ?? "" : written.unit
            return paid == [""] ? unit : unit.lowercased()
        }
        let units = Set(given.map(own))
        let family = families.indices.first { index in (index == money) == (paid != [""]) && units.allSatisfy { families[index][$0] != nil } }
        let sizes = family.map { families[$0] } ?? loose.first { sizes in units.allSatisfy { sizes[$0.lowercased()] != nil } }
        guard sizes != nil || units.count == 1 else { return nil }
        if sizes == nil, paid == [""], let unit = units.first, TableDates.months.contains(unit.lowercased()) { return nil }
        func size(_ written: Written) -> Double { sizes.flatMap { $0[own(written)] ?? $0[own(written).lowercased()] } ?? 1 }
        let values = zip(read, numbers).map { written, number in written.flatMap { written in number.map { $0 * size(written) } } }
        guard !doubtful, paid.count == 1, family != nil || units.count == 1,
              let greatest = zip(given, values.compactMap(\.self)).max(by: { abs($0.1) < abs($1.1) })?.0 else { return .ordinals(values) }
        let words = greatest.unit.isEmpty && greatest.currency.isEmpty ? head.flatMap { $0.known ? $0.unit : nil } ?? greatest : greatest
        return .amounts(values, TableUnit(kind: family.map(TableUnit.Kind.family) ?? .word(own(greatest)), currency: paid.first ?? "",
                                          before: words.before, after: words.after, size: size(greatest)))
    }

    private static func isIdentifier(_ header: String, _ numbers: [Double?]) -> Bool {
        let said = words(String(header.prefix { !"([".contains($0) }))
        guard let last = said.last else { return numbers.enumerated().allSatisfy { $0.element == Double($0.offset + 1) } }
        return said.count == 1 ? ids.contains(last) : idEndings.contains(last) && !measuring.contains(said[said.count - 2])
    }

    private static func headed(_ header: String) -> (unit: Written, known: Bool)? {
        let said = header.split(whereSeparator: \.isWhitespace)
        var text = header.matches(of: #/[(\[]([^)\]]*)[)\]]/#).last?.output.1
        if text == nil { text = said.last { $0 == "%" || $0.contains(where: isCurrency) } }
        if text == nil, said.count > 1, let last = said.last, currencies.contains(String(last)) { text = last }
        guard let text, text.contains(where: { $0.isLetter || $0 == "%" || isCurrency($0) }) else { return nil }
        let symbol = text.prefix(while: isCurrency), rest = text.dropFirst(symbol.count).trimmingCharacters(in: .whitespaces)
        guard !rest.contains(where: \.isNumber), let read = written("\(symbol)1\(rest.count > 1 ? " " : "")\(rest)") else {
            return (Written(unit: String(text)), false)
        }
        return (read, !read.currency.isEmpty || read.unit == "%" || families.contains { $0[read.unit] != nil })
    }

    private static func written(_ cell: String) -> Written? {
        var written = Written(), text = Substring(cell)
        if text.hasPrefix("("), text.hasSuffix(")") {
            text = text.dropFirst().dropLast()
            written.negative = true
        }
        func skipSpace() { text = text.drop(while: \.isWhitespace) }
        func takeCurrency() {
            skipSpace()
            let letters = text.prefix { $0.isLetter }
            let after = text[letters.endIndex...]
            if letters.count <= 3, let symbol = after.first, isCurrency(symbol) {
                written.currency = String(letters) + String(symbol)
                text = after.dropFirst()
            } else if currencies.contains(String(letters)) {
                written.currency = String(letters)
                text = after
            } else { return }
            written.before = written.currency + (text.first?.isWhitespace == true ? " " : "")
            skipSpace()
        }
        func takeSign() {
            skipSpace()
            guard let sign = text.first, "+-−".contains(sign) else { return }
            if sign != "+" { written.negative.toggle() }
            text = text.dropFirst()
        }
        skipSpace()
        while let mark = text.first, "~≈<>≤≥".contains(mark) { text = text.dropFirst() }
        takeSign()
        takeCurrency()
        takeSign()
        if text.first == "#" {
            written.ranked = true
            text = text.dropFirst()
        }
        let digits = text.prefix { $0.isASCII && $0.isNumber || ".,٫٬'’_ \u{00A0}\u{202F}".contains($0) }
        guard digits.first.map({ $0.isNumber || ".,٫".contains($0) }) == true, !digits.contains(", "), !digits.contains(". ") else { return nil }
        written.digits = String(digits.filter { !"'’_ \u{00A0}\u{202F}".contains($0) })
        text = text[digits.endIndex...]
        let spaced = digits.last?.isWhitespace == true || text.first?.isWhitespace == true
        var unit = text.trimmingCharacters(in: .whitespaces)
        written.after = (spaced && !unit.isEmpty ? " " : "") + unit
        if let symbol = unit.last, isCurrency(symbol) {
            written.currency = String(symbol)
            unit = unit.dropLast().trimmingCharacters(in: .whitespaces)
        } else if unit.count >= 3, currencies.contains(String(unit.suffix(3))) {
            written.currency = String(unit.suffix(3))
            unit = unit.dropLast(3).trimmingCharacters(in: .whitespaces)
        }
        guard unit.count <= 12, !unit.contains(where: { $0.isWhitespace || $0.isNumber || "-–/.:,".contains($0) }) else { return nil }
        written.unit = unit
        return written
    }

    private static func isCurrency(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.generalCategory == .currencySymbol
    }

    private static func number(_ text: String, decimal: Character) -> Double? {
        let grouping: Character = decimal == "." ? "," : "."
        let digits = text.contains("٫") || text.contains("٬")
            ? text.replacingOccurrences(of: "٫", with: String(decimal)).replacingOccurrences(of: "٬", with: String(grouping)) : text
        let parts = digits.split(separator: decimal, omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let whole: String
        if parts[0].contains(grouping) {
            guard !parts[0].hasPrefix("0"), let grouped = grouped(parts[0], by: grouping) else { return nil }
            whole = grouped
        } else { whole = String(parts[0]) }
        guard parts.count == 2 else { return Double(whole) }
        guard !parts[1].contains(grouping) else { return nil }
        return Double(whole + "." + parts[1])
    }

    private static func grouped(_ text: Substring, by mark: Character) -> String? {
        let groups = text.split(separator: mark, omittingEmptySubsequences: false)
        guard let first = groups.first, (1...3).contains(first.count), groups.dropFirst().allSatisfy({ (2...3).contains($0.count) }),
              groups.last?.count == 3 else { return nil }
        return groups.joined()
    }
}
