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
    }

    public var text: String {
        let separator = String(Character(delimiter))
        return rows.map { row in row.fields.map(\.raw).joined(separator: separator) + row.end }.joined()
    }

    public var width: Int { rows.map(\.fields.count).max() ?? 0 }

    public mutating func set(row: Int, column: Int, to value: String) {
        guard rows.indices.contains(row), column >= 0 else { return }
        if rows[row].fields.count <= column {
            rows[row].fields += Array(repeating: Field(value: "", raw: ""), count: column + 1 - rows[row].fields.count)
        }
        let needsQuotes = value.unicodeScalars.contains { $0 == delimiter || $0 == "\"" || $0 == "\n" || $0 == "\r" }
            || value.isEmpty && rows[row].fields.count == 1
        rows[row].fields[column] = Field(value: value, raw: needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value)
    }

    public mutating func addRow() {
        if let last = rows.indices.last, rows[last].end.isEmpty { rows[last].end = lineEnd }
        let columns = max(1, width)
        let blank = Field(value: "", raw: columns == 1 ? "\"\"" : "")
        rows.append(Row(fields: Array(repeating: blank, count: columns), end: lineEnd))
    }

    public mutating func addColumn() {
        guard !rows.isEmpty else { return addRow() }
        let wide = width + 1
        for index in rows.indices {
            rows[index].fields += Array(repeating: Field(value: "", raw: ""), count: wide - rows[index].fields.count)
        }
    }
}
