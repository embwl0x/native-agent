import Foundation
// Blueprint: | `ChatTableOrder.swift` | A transcript table's columns, each read once as what it holds (`TableColumn`), and the row order a click on a header gives, a row still being written staying last |

public struct ChatTableOrder: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public var column: Int
        public var descending: Bool

        public init(column: Int, descending: Bool = false) { (self.column, self.descending) = (column, descending) }

        public static func after(_ current: Choice?, pressing column: Int) -> Choice? {
            guard let current, current.column == column else { return Choice(column: column) }
            return current.descending ? nil : Choice(column: column, descending: true)
        }
    }

    let columns: [TableColumn]
    let summaries: [Set<Int>]
    let rowCount: Int
    let unfinished: Bool

    public init(header: [String], rows written: [[String]], unfinished: Bool = false) {
        self.unfinished = unfinished && !written.isEmpty
        let rows = self.unfinished ? written.dropLast() : written[...]
        rowCount = rows.count
        let cells = header.indices.map { column in
            rows.map { $0.indices.contains(column) ? $0[column].trimmingCharacters(in: .whitespacesAndNewlines) : "" }
        }
        var read = cells.map(TableColumn.words)
        var summaries = Array(repeating: Set<Int>(), count: header.count)
        var pending: [Int] = []
        for column in header.indices {
            if cells[column].contains(where: TableChart.isSummaryLabel) { pending.append(column) }
            else { read[column] = TableColumn(cells[column], under: header[column]) }
        }
        for column in pending {
            let totals = TableChart.summaries(in: cells[column], columns: read)
            summaries[column] = totals
            read[column] = TableColumn(cells[column], under: header[column], skipping: totals)
        }
        self.summaries = summaries
        columns = read
    }

    public func holdsNumbers(_ column: Int) -> Bool { columns.indices.contains(column) && columns[column].numbers != nil }

    public func canSort(_ column: Int) -> Bool {
        guard columns.indices.contains(column) else { return false }
        switch columns[column] {
        case .unresolvedAmount: return false
        case .words, .amounts, .moments, .ordinals: return true
        }
    }

    public func rows(_ choice: Choice?) -> [Int] {
        sorted(choice) + (unfinished ? [rowCount] : [])
    }

    private func sorted(_ choice: Choice?) -> [Int] {
        guard let choice, canSort(choice.column) else { return Array(0..<rowCount) }
        if case .words(let words) = columns[choice.column] {
            let locale = UserLocale.current, blank = words.map(TableAmount.isBlank)
            return ordered(descending: choice.descending, blank: { blank[$0] }) {
                words[$0].compare(words[$1], options: [.caseInsensitive, .widthInsensitive, .numeric], locale: locale)
            }
        }
        guard let numbers = columns[choice.column].numbers else { return Array(0..<rowCount) }
        return ordered(descending: choice.descending, blank: { numbers[$0] == nil }) {
            let (first, second) = (numbers[$0] ?? 0, numbers[$1] ?? 0)
            return first == second ? .orderedSame : first < second ? .orderedAscending : .orderedDescending
        }
    }

    private func ordered(descending: Bool, blank: (Int) -> Bool, _ compare: (Int, Int) -> ComparisonResult) -> [Int] {
        (0..<rowCount).sorted { first, second in
            let (firstBlank, secondBlank) = (blank(first), blank(second))
            if firstBlank != secondBlank { return secondBlank }
            let result = firstBlank ? .orderedSame : compare(first, second)
            if result == .orderedSame { return first < second }
            return result == (descending ? .orderedDescending : .orderedAscending)
        }
    }
}
