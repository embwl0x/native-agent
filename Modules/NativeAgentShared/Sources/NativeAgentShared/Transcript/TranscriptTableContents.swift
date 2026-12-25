import Foundation
import SwiftUI
// Blueprint: | `TranscriptTableContents.swift` | A transcript table read once for every door: its styled cells, the same cells as plain words for sorting, copying, charting and reading each value with its labels, the side each column sits on (numbers and dates trailing), and the chart it can be seen as (`TableChart`) |

public struct TranscriptTableContents: Equatable {
    public let header: [AttributedString]
    public let rows: [[AttributedString]]
    public let plainHeader: [String]
    public let plainRows: [[String]]
    public let order: ChatTableOrder
    public let aligns: [ChatMarkdownTable.Align]
    public let chart: TableChart?
    public let layout: LayoutDirection

    public init(_ table: ChatMarkdownTable) {
        let columns = 0..<table.columnCount
        func styled(_ row: [String]) -> [AttributedString] {
            columns.map { table.styled(row, $0) }
        }
        let header = styled(table.header), rows = table.rows.map(styled)
        let plainHeader = header.map { String($0.characters) }, plainRows = rows.map { $0.map { String($0.characters) } }
        let order = ChatTableOrder(header: plainHeader, rows: plainRows, unfinished: table.unfinished == true)
        self.header = header
        self.rows = rows
        self.plainHeader = plainHeader
        self.plainRows = plainRows
        self.order = order
        self.layout = TranscriptDirection.layout(of: plainHeader)
        self.aligns = columns.map { table.align($0) == .leading && order.holdsNumbers($0) ? .trailing : table.align($0) }
        let labels = TableChart.Labels(header: plainHeader, cells: plainRows, order: order)
        self.chart = labels.flatMap { TableChart(labels: $0, order: order) }
    }

    public func columnName(_ column: Int) -> String {
        plainHeader[column].isEmpty ? "Column \(column + 1)" : plainHeader[column]
    }

    public func cellReading(_ row: Int, _ column: Int) -> String {
        let cells = plainRows[row]
        let name = column > 0 && !cells[0].isEmpty ? cells[0] + ", " : ""
        return name + columnName(column) + ", " + (cells[column].isEmpty ? "Blank" : cells[column])
    }

    public func copied(in sequence: [Int]) -> (text: String, html: String) {
        let shown = [plainHeader] + sequence.map { plainRows[$0] }
        return (ChatMarkdownTable.tabSeparated(shown), ChatMarkdownTable.html(shown, aligns: aligns, rightToLeft: layout == .rightToLeft))
    }

    public func taken(_ row: Int) -> String { ChatMarkdownTable.tabSeparated([plainRows[row]]) }
}
