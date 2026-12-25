import Foundation
import NativeAgentShared
// Blueprint: | `SheetSpot.swift` | A cell named by what it is: its table as it stood when the cell was opened, so in a changed table its row is the one whose other cells read the same under their headings, once then and once now, and its column the one whose heading stands once then and once now; only a table that has not changed is trusted by its numbers, and rows or headings that read alike name none |

struct SheetSpot: Equatable {
    let row: Int
    let column: Int
    let opened: [[String]]

    var fields: [String] { opened[row] }
    var words: String { Self.value(fields, column) }
    var heading: String { Self.value(opened[0], column) }

    init?(_ table: SheetTable, row: Int, column: Int) {
        self.init(table.grid, row: row, column: column)
    }

    fileprivate init?(_ grid: [[String]], row: Int, column: Int) {
        guard grid.indices.contains(row), column >= 0 else { return nil }
        self.row = row
        self.column = column
        opened = grid
    }

    fileprivate static func value(_ fields: [String], _ column: Int) -> String { fields.indices.contains(column) ? fields[column] : "" }

    fileprivate func columns(in grid: [[String]]) -> [Int: Int]? {
        guard let now = grid.first, let then = opened.first else { return nil }
        guard then.indices.contains(column), !opened.contains(where: { $0.count > then.count }),
              !grid.contains(where: { $0.count > now.count }), Set(then).count == then.count else { return nil }
        let places = Dictionary(grouping: now.indices) { now[$0] }
        var found: [Int: Int] = [:]
        for (index, heading) in then.enumerated() {
            guard let matches = places[heading], matches.count == 1 else { return nil }
            found[index] = matches[0]
        }
        return found
    }

    fileprivate func found(in grid: [[String]]) -> SheetSpot? {
        if grid == opened { return self }
        guard let columns = self.columns(in: grid), let column = columns[self.column] else { return nil }
        if row == 0 { return SheetSpot(grid, row: 0, column: column) }
        let others = columns.filter { $0.key != self.column }
        for index in opened.indices.dropFirst() where index != row {
            if others.keys.allSatisfy({ Self.value(opened[index], $0) == Self.value(fields, $0) }) { return nil }
        }
        var match: Int?
        for index in grid.indices.dropFirst() {
            guard others.allSatisfy({ then, now in Self.value(grid[index], now) == Self.value(fields, then) }) else { continue }
            guard match == nil else { return nil }
            match = index
        }
        return match.flatMap { SheetSpot(grid, row: $0, column: column) }
    }
}

extension SheetTable: MakePiece {
    static var noun: String { "table" }
    static var spotChanged: String { "This table changed while you wrote, so I can't tell which cell yours belongs in. It is not saved." }

    var grid: [[String]] { rows.map { $0.fields.map(\.value) } }

    func place(_ spot: SheetSpot) -> SheetSpot? {
        spot.found(in: grid).flatMap { $0.words == spot.words ? $0 : nil }
    }

    func holds(_ spot: SheetSpot, _ words: String) -> Bool { spot.found(in: grid)?.words == words }

    func nearest(_ spot: SheetSpot) -> (spot: SheetSpot, words: String, name: String?)? {
        let grid = self.grid
        guard spot.row > 0, let columns = spot.columns(in: grid), let column = columns[spot.column] else { return nil }
        let clues = columns.filter { $0.value != column && !SheetSpot.value(spot.fields, $0.key).isEmpty }
        var best: Int?, most = 0
        for index in grid.indices.dropFirst() {
            let count = clues.count { then, now in SheetSpot.value(grid[index], now) == SheetSpot.value(spot.fields, then) }
            if count > most { most = count; best = index }
            else if count == most { best = nil }
        }
        guard let best, let now = SheetSpot(grid, row: best, column: column) else { return nil }
        return (now, now.words, Self.named(now))
    }

    static func opened(_ spot: SheetSpot) -> String? { named(spot) + " read \u{201C}" + spot.words + "\u{201D}." }

    mutating func write(_ spot: SheetSpot, _ words: String) -> Bool {
        guard rows.indices.contains(spot.row) else { return false }
        set(row: spot.row, column: spot.column, to: words)
        return true
    }

    private static func named(_ spot: SheetSpot) -> String {
        if spot.row == 0 { return "The heading of column \(spot.column + 1)" }
        let column = spot.heading.isEmpty ? "Column \(spot.column + 1)" : "\u{201C}" + spot.heading + "\u{201D}"
        let row = spot.fields.lazy.filter { !$0.isEmpty }.prefix(4).joined(separator: " · ")
        return column + (row.isEmpty ? " in an empty row" : " in the row \u{201C}" + row + "\u{201D}")
    }
}
