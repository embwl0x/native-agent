import Foundation
// Blueprint: | `ChatMarkdownTable+Hand.swift` | A table's row and its selected chart cell as the thing the user holds, and that row found again in the table by its cells, never by its number alone |

extension InHand {
    public static func row(_ row: Int, cells: [String], under header: [String]) -> InHand {
        InHand(.row, line: cells.filter { !$0.isEmpty }.joined(separator: " \u{00B7} "), message: "", start: Place(block: "", offset: row),
               words: zip(header, cells).map { $0.isEmpty ? $1 : $0 + ": " + $1 }.joined(separator: "\n"))
    }
}

extension ChatMarkdownTable {
    public func reading(of held: InHand) -> (row: Int, point: InHand.Point)? {
        guard held.kind == .row, let point = held.point, let column = point.column else { return nil }
        let columns = columnCount, header = plain(self.header, columns: columns)
        guard header.indices.contains(column) else { return nil }
        func matches(_ actual: String, _ given: String) -> Bool {
            actual == given || TurnSecretRedactor.redactText(actual) == given
        }
        var taken: Set<String> = []
        for earlier in 0..<column { _ = TableChart.seriesName(header, column: earlier, taken: &taken) }
        let series = TableChart.seriesName(header, column: column, taken: &taken) { matches($0, point.series) }
        guard matches(series, point.series) else { return nil }
        func cell(_ row: Int) -> InHand.Point? {
            let cells = plain(rows[row], columns: columns)
            guard !cells[column].isEmpty, matches(cells[column], point.value),
                  let name = cells.indices.first(where: { $0 != column && !cells[$0].isEmpty && matches(cells[$0], point.x) }) else { return nil }
            if let words = held.words, words != InHand.row(row, cells: cells, under: header).words { return nil }
            return InHand.Point(series: series, x: cells[name], value: cells[column], column: column)
        }
        if let row = held.start?.offset, rows.indices.contains(row), let actual = cell(row) { return (row, actual) }
        for row in rows.indices where row != held.start?.offset {
            if let actual = cell(row) { return (row, actual) }
        }
        return nil
    }

    public func row(of held: InHand) -> Int? {
        guard held.kind == .row else { return nil }
        if held.point != nil { return reading(of: held)?.row }
        let columns = columnCount, header = plain(self.header, columns: columns)
        func matches(_ position: Int) -> Bool {
            let row = InHand.row(position, cells: plain(rows[position], columns: columns), under: header)
            if let words = held.words { return row.words == words }
            return row.shown == held.shown || InHand.line(TurnSecretRedactor.redactText(row.line)) == held.shown
        }
        if let row = held.start?.offset, rows.indices.contains(row), matches(row) { return row }
        return rows.indices.first { $0 != held.start?.offset && matches($0) }
    }

    func plain(_ row: [String], columns: Int) -> [String] {
        (0..<columns).map { String(styled(row, $0).characters) }
    }
}
