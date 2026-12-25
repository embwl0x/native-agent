import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `SheetGrid.swift` | `SheetGrid`: a table of any size drawn by the cells in sight, its heading row standing above what scrolls and moving across with it, and brought to one cell when asked; `SheetLayout`, where every row and column stands |

struct SheetCell: Hashable {
    let row: Int
    let column: Int
}

struct SheetLayout {
    let rows: Int
    let lefts: [CGFloat]
    let rowHeight: CGFloat

    private static let measured = 200
    private static let widths: ClosedRange<CGFloat> = 64...320

    init(_ table: SheetTable, rowHeight: CGFloat) {
        var most = Array(repeating: 0, count: table.width)
        for row in table.rows.prefix(Self.measured) {
            for (column, field) in row.fields.enumerated() { most[column] = max(most[column], field.value.prefix(60).count) }
        }
        var lefts: [CGFloat] = [0]
        for characters in most {
            let width = CGFloat(characters) * rowHeight * 0.29 + NativeAgentSpacing.sm * 2
            lefts.append((lefts.last ?? 0) + min(max(width, Self.widths.lowerBound), Self.widths.upperBound).rounded())
        }
        rows = table.rows.count
        self.lefts = lefts
        self.rowHeight = rowHeight
    }

    var columns: Int { lefts.count - 1 }
    var width: CGFloat { lefts.last ?? 0 }
    var scrolled: CGFloat { CGFloat(max(0, rows - 1)) * rowHeight }
    @MainActor var height: CGFloat {
        CGFloat(rows) * rowHeight
            + (NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
    }

    func width(of column: Int) -> CGFloat { lefts[column + 1] - lefts[column] }

    func rows(from first: Int, height: CGFloat) -> Range<Int> {
        let end = min(rows, first + Int((height / rowHeight).rounded(.up)) + SheetSight.rows * 2)
        return min(max(1, first - SheetSight.rows), max(1, end))..<max(1, end)
    }

    func columns(from left: CGFloat, width: CGFloat) -> Range<Int> {
        MadeLayout.visible(columns, before: { lefts[$0 + 1] <= left - SheetSight.across },
                           past: { lefts[$0] >= left + width + SheetSight.across * 2 })
    }
}

struct SheetSight: Equatable {
    static let rows = 16
    static let across: CGFloat = 256
    var row = 1
    var left: CGFloat = 0

    init() {}
    init(_ offset: CGPoint, rowHeight: CGFloat) {
        row = 1 + Int(max(0, offset.y) / rowHeight) / Self.rows * Self.rows
        left = (max(0, offset.x) / Self.across).rounded(.down) * Self.across
    }
}

struct SheetGoal: Equatable {
    let cell: SheetCell
    let turn: Int
}

@MainActor @Observable final class SheetScroll {
    fileprivate(set) var x: CGFloat = 0
    @ObservationIgnored fileprivate var y: CGFloat = 0
}

struct SheetGrid<Cell: View>: View {
    let layout: SheetLayout
    let goal: SheetGoal?
    @ViewBuilder let cell: (SheetCell) -> Cell
    @State private var position = ScrollPosition(edge: .top)
    @State private var sight = SheetSight()
    @State private var scroll = SheetScroll()

    var body: some View {
        GeometryReader { proxy in
            let columns = layout.columns(from: sight.left, width: proxy.size.width)
            let below = max(0, proxy.size.height - layout.rowHeight)
            VStack(alignment: .leading, spacing: 0) {
                SheetHeading(scroll: scroll) { line(0, columns) }
                    .frame(width: proxy.size.width, height: layout.rowHeight, alignment: .topLeading)
                    .clipped()
                    .contentShape(Rectangle())
                ScrollView(layout.scrolled <= below ? .horizontal : [.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        ForEach(layout.rows(from: sight.row, height: below), id: \.self) { row in
                            line(row, columns).offset(y: CGFloat(row - 1) * layout.rowHeight)
                        }
                    }
                    .frame(width: max(layout.width, proxy.size.width), height: layout.scrolled, alignment: .topLeading)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: CGPoint.self, of: { geometry in
                    CGPoint(x: geometry.contentOffset.x + geometry.contentInsets.leading, y: geometry.contentOffset.y + geometry.contentInsets.top)
                }, action: { _, now in
                    (scroll.x, scroll.y) = (now.x, now.y)
                    let near = SheetSight(now, rowHeight: layout.rowHeight)
                    if sight != near { sight = near }
                })
            }
            .onChange(of: goal, initial: true) { _, goal in
                if let goal { bring(goal.cell, into: CGSize(width: proxy.size.width, height: below)) }
            }
        }
    }

    private func line(_ row: Int, _ columns: Range<Int>) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(columns, id: \.self) { column in
                cell(SheetCell(row: row, column: column))
                    .frame(width: layout.width(of: column), height: layout.rowHeight)
                    .offset(x: layout.lefts[column])
            }
        }
        .frame(width: layout.width, height: layout.rowHeight, alignment: .topLeading)
    }

    private func bring(_ cell: SheetCell, into view: CGSize) {
        guard cell.column < layout.columns, cell.row < layout.rows else { return }
        let left = layout.lefts[cell.column], right = layout.lefts[cell.column + 1], top = CGFloat(cell.row - 1) * layout.rowHeight
        var point = CGPoint(x: scroll.x, y: scroll.y)
        if left < point.x || right > point.x + view.width { point.x = min(max(0, left - view.width / 3), max(0, layout.width - view.width)) }
        if cell.row > 0, top < point.y || top + layout.rowHeight > point.y + view.height {
            point.y = min(max(0, top - view.height / 2), max(0, layout.scrolled - view.height))
        }
        guard point != CGPoint(x: scroll.x, y: scroll.y) else { return }
        position.scrollTo(point: point)
    }
}

private struct SheetHeading<Line: View>: View {
    let scroll: SheetScroll
    @ViewBuilder let line: Line
    var body: some View { line.offset(x: -scroll.x) }
}
