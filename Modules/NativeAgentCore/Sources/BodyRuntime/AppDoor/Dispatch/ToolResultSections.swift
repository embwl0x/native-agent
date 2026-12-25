import Foundation
import PersistenceCore
// Blueprint: | `ToolResultSections.swift` | Structured result sections, head and tail previews, and search. Oversized locations point to raw recovery. |

package enum ToolResultSections {
    package static let pageBudget = 12_000
    package static let largestValue = 24_000

    package static func projection(content: String, value: JSONValue?, budget: Int) throws -> (sections: [Search.Section], pageStarts: [Int], textPreviews: [JSONValue]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var sections: [Search.Section] = []
        var pageStarts = [0], pageBytes = 2
        var textPreviews: [JSONValue] = []
        var previewRoom = budget - 2
        let wholeValueBudget = max(budget, largestValue) - 1_024
        func preview(_ text: String, path: [JSONValue], encodedBytes: Int) throws {
            guard encodedBytes > wholeValueBudget, previewRoom > 0 else { return }
            let headBudget = budget / 8, tailBudget = budget / 2
            let head = edge(Array(text.unicodeScalars.prefix(headBudget)), tail: false, budget: headBudget)
            let tail = edge(Array(text.unicodeScalars.suffix(tailBudget)), tail: true, budget: tailBudget)
            let row: JSONValue = .object(["path": .array(path), "head": .string(head), "tail": .string(tail)])
            let bytes = try row.serialize(pretty: false).utf8.count + 2
            guard bytes <= previewRoom else { return }
            textPreviews.append(row)
            previewRoom -= bytes
        }
        func append(_ value: JSONValue, path: [JSONValue], line: Int? = nil) throws {
            let encoded = try value.serialize(pretty: false)
            if (value.objectValue != nil || value.arrayValue != nil),
               encoded.utf8.count > wholeValueBudget {
                try visit(value, path: path)
                return
            }
            if case .string(let text) = value, encoded.utf8.count > wholeValueBudget {
                if line == nil { try preview(text, path: path, encodedBytes: encoded.utf8.count) }
                var piece = "", bytes = 2
                for scalar in text.unicodeScalars {
                    let cost = scalar.jsonTextBytes
                    if bytes + cost > budget - 1_024, !piece.isEmpty {
                        try append(.string(piece), path: path, line: line)
                        piece = ""; bytes = 2
                    }
                    piece.unicodeScalars.append(scalar)
                    bytes += cost
                }
                try append(.string(piece), path: path, line: line)
                return
            }
            var row: [String: JSONValue] = ["path": .array(path), "value": value]
            if let line { row["line"] = .int(Int64(line)) }
            var rowBytes = try JSONValue.object(row).serialize(pretty: false).utf8.count
            if rowBytes > max(budget, largestValue) - 2 {
                row = [
                    "raw_byte_start": .int(0),
                    "raw_byte_end": .int(Int64(content.utf8.count)),
                    "detail": .string("""
                        This section and its location are too large for one page. Read the original with raw=true and follow next_page; nothing \
                        was discarded.
                        """),
                ]
                rowBytes = try JSONValue.object(row).serialize(pretty: false).utf8.count
            }
            let searchable: String
            if case .string(let text) = value { searchable = text }
            else { searchable = String(decoding: try encoder.encode(value), as: UTF8.self) }
            if pageBytes + rowBytes + 1 > budget, pageBytes > 2 {
                pageStarts.append(sections.count)
                pageBytes = 2
            }
            sections.append((.object(row), searchable, pageStarts.count - 1, nil))
            pageBytes += rowBytes + 1
        }
        func visit(_ value: JSONValue, path: [JSONValue]) throws {
            switch value {
            case .string(let text):
                try preview(text, path: path, encodedBytes: value.serialize(pretty: false).utf8.count)
                var start = text.startIndex
                let first = sections.count
                var line = 1
                while let range = text.rangeOfCharacter(from: .newlines, range: start..<text.endIndex) {
                    let end = text[range] == "\r" && range.upperBound < text.endIndex && text[range.upperBound] == "\n"
                        ? text.index(after: range.upperBound) : range.upperBound
                    try append(.string(String(text[start..<end])), path: path, line: line)
                    line += 1
                    start = end
                }
                if start < text.endIndex || line == 1 {
                    try append(.string(String(text[start...])), path: path, line: line)
                }
                let total = start < text.endIndex || line == 1 ? line : line - 1
                for index in first..<sections.count { sections[index].lineCount = total }
            case .array(let values):
                if values.isEmpty { try append(value, path: path) }
                for (index, item) in values.enumerated() {
                    let itemPath = path + [.int(Int64(index))]
                    try append(item, path: itemPath)
                }
            case .object(let fields):
                if fields.isEmpty { try append(value, path: path) }
                let priority = ["pending_ids", "results", "hits", "matches", "text", "content", "items", "checks", "traces", "receipts", "rows",
                                "events",
                                "status", "reason", "error", "detail", "message", "result"]
                let rank = Dictionary(uniqueKeysWithValues: try fields.map { key, value in
                    let bytes = try value.serialize(pretty: false).utf8.count
                    return (key, bytes <= 1_024 ? (0, bytes) : priority.firstIndex(of: key).map { (1, $0) } ?? (2, bytes))
                })
                let keys = fields.keys.sorted { rank[$0]! == rank[$1]! ? $0 < $1 : rank[$0]! < rank[$1]! }
                for key in keys { try visit(fields[key]!, path: path + [.string(key)]) }
            default: try append(value, path: path)
            }
        }
        try visit(value ?? .string(content), path: [])
        pageStarts.append(sections.count)
        return (sections, pageStarts, textPreviews)
    }

    static let matchWindow = 400
    static let contextWindow = 200
    static let pointerFields = 96

    package struct Search: Sendable {
        package typealias Section = (value: JSONValue, text: String, page: Int, lineCount: Int?)
        package enum Reading: String, Sendable { case phrase, words }
        package let query: String
        package private(set) var reading = Reading.phrase
        private let words: [String]
        private var terms: [String]
        private let budget: Int
        package private(set) var pages: [[JSONValue]] = [[]]
        package private(set) var searched = 0
        package private(set) var complete = false
        private var bytes = 2
        private var lastRow: JSONValue?

        package init(query: String, budget: Int) {
            self.query = query
            self.words = query.split(whereSeparator: \.isWhitespace).map(String.init)
            self.terms = [query.trimmingCharacters(in: .whitespacesAndNewlines)]
            self.budget = budget
        }

        package mutating func fill(through page: Int, _ projection: [Section]) {
            while !complete, pages.count - 1 <= page { step(projection) }
            guard complete, reading == .phrase, words.count > 1, pages[0].isEmpty else { return }
            reading = .words
            terms = words
            pages = [[]]; searched = 0; complete = false; bytes = 2; lastRow = nil
            while !complete, pages.count - 1 <= page { step(projection) }
        }

        private mutating func step(_ projection: [Section]) {
            guard searched < projection.count else { complete = true; return }
            let start = searched
            var end = start + 1
            while end < projection.count, ToolResultSections.continues(end, projection) { end += 1 }
            searched = end
            guard let row = ToolResultSections.firstMatch(in: start..<end, projection, terms: terms, budget: budget),
                  row.value != lastRow else { return }
            lastRow = row.value
            if bytes + row.bytes > budget, !pages[pages.count - 1].isEmpty {
                pages.append([]); bytes = 2
            }
            pages[pages.count - 1].append(row.value)
            bytes += row.bytes
        }
    }

    private static func field(_ index: Int, _ key: String, in projection: [Search.Section]) -> JSONValue? { projection[index].value.objectValue?[key] }

    private static func continues(_ index: Int, _ projection: [Search.Section]) -> Bool {
        guard index > 0, let path = field(index, "path", in: projection), path == field(index - 1, "path", in: projection),
              field(index, "value", in: projection)?.stringValue != nil, field(index - 1, "value", in: projection)?.stringValue != nil else { return false }
        return field(index, "line", in: projection) == field(index - 1, "line", in: projection)
    }

    private static func firstMatch(in unit: Range<Int>, _ projection: [Search.Section], terms: [String],
                                   budget: Int) -> (value: JSONValue, bytes: Int)? {
        let index = unit.lowerBound
        let text: String = unit.count == 1 ? projection[index].text : projection[unit].map { $0.text }.joined()
        var earliest: Range<String.Index>?
        for term in terms {
            guard let hit = text.range(of: term, options: .caseInsensitive, locale: .current), !hit.isEmpty else { return nil }
            if earliest.map({ hit.lowerBound < $0.lowerBound }) ?? true { earliest = hit }
        }
        guard let match = earliest else { return nil }
        guard let path = field(index, "path", in: projection) else {
            return (value: projection[index].value, bytes: size(projection[index].value.objectValue ?? [:], budget) + pointerFields)
        }
        let line = field(index, "line", in: projection)
        let scalars = text.unicodeScalars
        var end = scalars.endIndex
        if line != nil {
            while end > scalars.startIndex, CharacterSet.newlines.contains(scalars[scalars.index(before: end)]) {
                end = scalars.index(before: end)
            }
        }
        let window = around(match, in: scalars, end: end)
        var piece = index
        if unit.count > 1 {
            var offset = scalars.distance(from: scalars.startIndex, to: match.lowerBound)
            while piece + 1 < unit.upperBound {
                let count = projection[piece].text.unicodeScalars.count
                guard offset >= count else { break }
                offset -= count
                piece += 1
            }
        }
        var row: [String: JSONValue] = ["path": path, "text": .string(String(scalars[window])),
                                        "section_page": .int(Int64(projection[piece].page))]
        row["section"] = .int(Int64(piece + 1))
        if let line {
            row["line"] = line
            row["line_count"] = projection[piece].lineCount.map { .int(Int64($0)) }
        }
        if line == nil || window != scalars.startIndex..<end || unit.count > 1 {
            row["offset"] = .int(Int64(scalars.distance(from: scalars.startIndex, to: window.lowerBound)))
            row["length"] = .int(Int64(scalars.count))
        }
        if case .int(let number)? = line {
            let before = unit.lowerBound - 1
            if before >= 0, field(before, "path", in: projection) == path, field(before, "line", in: projection) == .int(number - 1) {
                let head = before > 0 && continues(before, projection) ? before - 1 : before
                row["before"] = .string(edge(lines(head...before, projection), tail: true, budget: contextWindow))
            }
            let after = unit.upperBound
            if after < projection.count, field(after, "path", in: projection) == path, field(after, "line", in: projection) == .int(number + 1) {
                row["after"] = .string(edge(lines(after...after, projection), tail: false, budget: contextWindow))
            }
        }
        var bytes = size(row, budget)
        if bytes > budget - 2 {
            row["before"] = nil; row["after"] = nil
            bytes = size(row, budget)
        }
        if bytes > budget - 2 {
            row["path"] = nil
            row["detail"] = .string("This match's path is too large to show here; section_page reads its whole section.")
            bytes = size(row, budget)
        }
        return (value: .object(row), bytes: bytes)
    }

    private static func lines(_ pieces: ClosedRange<Int>, _ projection: [Search.Section]) -> [Unicode.Scalar] {
        var scalars: [Unicode.Scalar] = []
        for piece in pieces { scalars.append(contentsOf: projection[piece].text.unicodeScalars) }
        while let end = scalars.last, CharacterSet.newlines.contains(end) { scalars.removeLast() }
        return scalars
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func size(_ row: [String: JSONValue], _ budget: Int) -> Int {
        ((try? JSONValue.object(row).serialize(pretty: false))?.utf8.count ?? budget) + 2
    }

    private static func around(_ match: Range<String.Index>, in scalars: String.UnicodeScalarView,
                               end: String.Index) -> Range<String.Index> {
        var lower = match.lowerBound, upper = match.lowerBound, spent = 0
        func take(_ index: String.Index) -> Bool {
            let next = spent + scalars[index].jsonTextBytes
            guard next <= matchWindow else { return false }
            spent = next
            return true
        }
        while upper < min(match.upperBound, end), take(upper) { upper = scalars.index(after: upper) }
        var growing = true
        while growing {
            growing = false
            if lower > scalars.startIndex, take(scalars.index(before: lower)) { lower = scalars.index(before: lower); growing = true }
            if upper < end, take(upper) { upper = scalars.index(after: upper); growing = true }
        }
        return lower..<upper
    }

    private static func edge(_ scalars: [Unicode.Scalar], tail: Bool, budget: Int) -> String {
        var kept = 0, spent = 0
        while kept < scalars.count {
            let next = spent + scalars[tail ? scalars.count - 1 - kept : kept].jsonTextBytes
            guard next <= budget else { break }
            spent = next; kept += 1
        }
        return string(tail ? scalars.suffix(kept) : scalars.prefix(kept))
    }
}
