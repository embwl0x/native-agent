import Foundation
// Blueprint: | `SheetTable.swift` | A table kept as a CSV or TSV file, read and written by the standard quoting rules |

public struct SheetTable: Sendable, Equatable {
    public struct Field: Sendable, Equatable {
        public var value: String
        public var raw: String
    }
    public struct Row: Sendable, Equatable {
        public var fields: [Field]
        public var end: String
    }

    public var rows: [Row]
    public let delimiter: Unicode.Scalar
    public let lineEnd: String
    public let isCutShort: Bool

    public static let readLimit = 24_000_000

    private static let delimiters: [String: Unicode.Scalar] = ["csv": ",", "tsv": "\t"]

    public static func delimiter(type: String) -> Unicode.Scalar? { delimiters[type.lowercased()] }

    public init(_ text: String, delimiter: Unicode.Scalar) {
        var rows: [Row] = [], fields: [Field] = [], firstEnd: String?
        var value = String.UnicodeScalarView(), raw = String.UnicodeScalarView()
        var quoted = false, quoteRead = false, pendingCR = false
        func endField() {
            fields.append(Field(value: String(value), raw: String(raw)))
            value = .init()
            raw = .init()
        }
        func endRow(_ end: String) {
            endField()
            rows.append(Row(fields: fields, end: end))
            fields = []
            if firstEnd == nil, !end.isEmpty { firstEnd = end }
        }
        for scalar in text.unicodeScalars {
            if pendingCR {
                pendingCR = false
                if scalar == "\n" {
                    endRow("\r\n")
                    continue
                }
                endRow("\r")
            }
            if quoted {
                if !quoteRead {
                    raw.append(scalar)
                    if scalar == "\"" { quoteRead = true } else { value.append(scalar) }
                    continue
                }
                quoteRead = false
                if scalar == "\"" {
                    raw.append(scalar)
                    value.append(scalar)
                    continue
                }
                quoted = false
            }
            switch scalar {
            case "\"" where raw.isEmpty:
                quoted = true
                raw.append(scalar)
            case delimiter: endField()
            case "\n": endRow("\n")
            case "\r": pendingCR = true
            default:
                value.append(scalar)
                raw.append(scalar)
            }
        }
        if pendingCR { endRow("\r") } else if quoted || !raw.isEmpty || !fields.isEmpty { endRow("") }
        self.rows = rows
        self.delimiter = delimiter
        self.lineEnd = firstEnd ?? "\n"
        self.isCutShort = quoted && !quoteRead
    }

    public var text: String {
        let separator = String(Character(delimiter))
        return rows.map { row in row.fields.map(\.raw).joined(separator: separator) + row.end }.joined()
    }

    public var width: Int { rows.lazy.map(\.fields.count).max() ?? 0 }

    public static func letters(_ column: Int) -> String {
        var rest = column, letters = ""
        repeat {
            letters = String(UnicodeScalar(UInt8(65 + rest % 26))) + letters
            rest = rest / 26 - 1
        } while rest >= 0
        return letters
    }

    public func heading(_ column: Int) -> String {
        let named = rows.first.flatMap { $0.fields.indices.contains(column) ? $0.fields[column].value : nil }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return named.isEmpty ? "Column " + Self.letters(column) : PartFace.oneLine(named, limit: 40)
    }

    public func place(row: Int, column: Int) -> String {
        row == 0 ? "the heading of column " + Self.letters(column) : heading(column) + ", row \(row + 1)"
    }

    public mutating func set(row: Int, column: Int, to value: String) {
        guard rows.indices.contains(row), column >= 0 else { return }
        if rows[row].fields.count <= column {
            rows[row].fields += Array(repeating: Field(value: "", raw: ""), count: column + 1 - rows[row].fields.count)
        }
        let raw = Self.encoded(value, delimiter: delimiter, alone: rows[row].fields.count == 1)
        rows[row].fields[column] = Field(value: value, raw: raw)
    }

    static func encoded(_ value: String, delimiter: Unicode.Scalar, alone: Bool) -> String {
        let needsQuotes = value.isEmpty && alone || value.unicodeScalars.contains { $0 == delimiter || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    public mutating func addRow() {
        if let last = rows.indices.last, rows[last].end.isEmpty { rows[last].end = lineEnd }
        let columns = max(1, width)
        let blank = Field(value: "", raw: columns == 1 ? "\"\"" : "")
        rows.append(Row(fields: Array(repeating: blank, count: columns), end: lineEnd))
    }

    public mutating func addColumn() {
        guard !rows.isEmpty else { return addRow() }
        let full = width, blank = Field(value: "", raw: "")
        for index in rows.indices where rows[index].fields.count == full { rows[index].fields.append(blank) }
        if rows[0].fields.count <= full { rows[0].fields += Array(repeating: blank, count: full + 1 - rows[0].fields.count) }
    }
}
