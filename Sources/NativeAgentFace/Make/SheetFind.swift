import Foundation
import NativeAgentShared
// Blueprint: | `SheetFind.swift` | Every cell of a whole table that holds some words, in reading order, looked for off the window's own thread and stopped when the words change |

struct SheetLook: Equatable {
    let words: String
    let table: SheetTable?
}

struct SheetFound: Equatable {
    var words = ""
    var cells: [SheetCell] = []
    var marked: Set<SheetCell> = []

    @concurrent static func cells(in table: SheetTable, holding words: String) async -> SheetFound? {
        var found = SheetFound(words: words)
        for (row, line) in table.rows.enumerated() {
            if row.isMultiple(of: 512), Task.isCancelled { return nil }
            for (column, field) in line.fields.enumerated()
            where field.value.range(of: words, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) != nil {
                found.cells.append(SheetCell(row: row, column: column))
            }
        }
        found.marked = Set(found.cells)
        return Task.isCancelled ? nil : found
    }
}
