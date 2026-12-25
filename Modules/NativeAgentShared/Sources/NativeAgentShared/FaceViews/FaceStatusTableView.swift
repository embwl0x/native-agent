import Foundation
import SwiftUI
// Blueprint: | `FaceStatusTableView.swift` | A status table block on one grid: its column headers in the family's label (caption, medium, quiet ink) on the rows' own columns when it has them, then rows of a label in the quiet ink, a magnitude bar in its own column between them when the values are numbers (the labels at their own width and the bar column taking the rest of the row, from 64 to 320 points, so label, bar and value read as one row and the bars as a chart; narrowing to 36 and then left out where the block is too narrow, so the bar yields before a label or value would be cut), and a value on the trailing column (a file path in either drawn as its name, the whole path its tooltip, long words cut in the middle; a name in a label's words under its dotted line, pointed at by itself); a numeric column in steady digits at one precision (the most decimals any cell has, at most one), each row's bar a 6-point round-capped run in the quiet ink exactly as long as its magnitude's share of the column's largest (at least one point when it is not zero, nothing for zero), growing from the column's leading edge when every value is 0 or more, from its trailing edge when every value is 0 or less, and when signs are mixed diverging from a zero rule at the column's middle (a negative running left, a positive right), none for zero; a calm row in neutral ink and a trouble or needsYou row's value in its status ink with the status's word before it in the same ink, said in words where there is no value, no chip or well behind it; the rows set from the block's top when a levelled row makes it taller, a plain "No rows" when empty, a value dimmed (a status ink to its own secondary level) when its row or the whole list is stale, unless contrast is raised, and one stale note for the table, each row known by its label (`LineKey`), so one that comes, goes or changes places moves itself, changes easing on the house glide (cross-fading under Reduce Motion), and the table spoken row by row |

struct FaceStatusTableView: View {
    private static let bar: CGFloat = 6
    private static let wide: CGFloat = 64
    private static let narrow: CGFloat = 36
    private static let widest: CGFloat = 320

    let table: PartFace.StatusTable
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quiet
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.faceFillsRow) private var fills

    var body: some View {
        let rows = table.rows ?? []
        let numbers = rows.compactMap { $0.value?.doubleValue }.filter(\.isFinite)
        let numeric = !numbers.isEmpty && rows.allSatisfy { $0.value == nil || $0.value?.doubleValue != nil }
        let places = numbers.contains { $0.rounded() != $0 } ? 1 : 0
        let top = numbers.map(abs).max() ?? 0
        let measured = numeric && top > 0
        let mixed = numbers.contains { $0 < 0 } && numbers.contains { $0 > 0 }
        let falling = !mixed && numbers.contains { $0 < 0 }
        let ink = FaceInk(style, quiet: quiet, contrast: contrast)
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if rows.isEmpty {
                ink.nothing("No rows", style)
            } else {
                Group {
                    if measured {
                        ViewThatFits(in: .horizontal) {
                            grid(rows, column: Self.wide, fluid: true, top: top, mixed: mixed, falling: falling, places: numeric ? places : nil, ink)
                            grid(rows, column: Self.narrow, top: top, mixed: mixed, falling: falling, places: numeric ? places : nil, ink)
                            grid(rows, column: nil, top: top, mixed: mixed, falling: falling, places: numeric ? places : nil, ink)
                        }
                    } else {
                        grid(rows, column: nil, top: top, mixed: mixed, falling: falling, places: numeric ? places : nil, ink)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(rows.map(spoken).joined(separator: "; ")))
                .modifier(FaceNamedLines(names: Dictionary(uniqueKeysWithValues: rows.enumerated().compactMap { index, row in
                    row.about.map { (index, $0) }
                }), worded: rows.contains { $0.named != nil }, reach: 3))
            }
            FaceStaleNote(stale: FaceStaleNote.merged([table.stale] + rows.map(\.stale)))
        }
        .frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .padding(style.insets)
        .animation(Animation.respecting(NativeAgentMotion.glideCurve, reduceMotion: reduceMotion), value: table)
    }

    private func grid(_ rows: [PartFace.StatusTable.Row], column: CGFloat?, fluid: Bool = false, top: Double, mixed: Bool, falling: Bool,
                      places: Int?, _ ink: FaceInk) -> some View {
        let reach: CGFloat? = fluid ? Self.widest : column
        let keys = LineKey.keys(rows.map { $0.label ?? "" })
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: NativeAgentSpacing.md, verticalSpacing: NativeAgentSpacing.sm) {
            if let columns = table.columns, !columns.isEmpty {
                GridRow {
                    head(columns[0], ink).frame(maxWidth: fluid ? nil : .infinity, alignment: .leading)
                    if let column, let reach {
                        Color.clear.frame(minWidth: column, maxWidth: reach).frame(height: 1).gridCellUnsizedAxes(.vertical)
                    }
                    head(columns.count > 1 ? columns[1] : "", ink).gridColumnAlignment(.trailing)
                }
            }
            ForEach(Array(zip(keys, rows.indices)), id: \.0) { _, index in
                let row = rows[index]
                GridRow {
                    label(row).font(style.detail).foregroundStyle(ink.quiet)
                        .frame(maxWidth: fluid ? nil : .infinity, alignment: .leading)
                        .faceNamedCell(index, row.about)
                    if let column, let reach {
                        GeometryReader { proxy in
                            magnitude(row.value?.doubleValue, column: proxy.size.width, top: top, mixed: mixed, falling: falling, ink)
                        }
                        .frame(minWidth: column, maxWidth: reach)
                        .frame(height: Self.bar + 6)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    }
                    value(row, places: places, ink).faceNamedCell(index, row.about).gridColumnAlignment(.trailing)
                }
            }
        }
    }

    private func magnitude(_ number: Double?, column: CGFloat, top: Double, mixed: Bool, falling: Bool, _ ink: FaceInk) -> some View {
        let reach = mixed ? column / 2 : column
        let length = number.map { $0.isFinite && $0 != 0 ? max(FaceInk.rule, reach * CGFloat(min(abs($0) / top, 1))) : 0 } ?? 0
        let negative = (number ?? 0) < 0
        let start: CGFloat = mixed ? (negative ? column / 2 - length : column / 2) : falling ? column - length : 0
        return ZStack(alignment: .leading) {
            if mixed {
                Rectangle().fill(ink.rule).frame(width: FaceInk.rule, height: Self.bar + 6).offset(x: column / 2 - FaceInk.rule / 2)
            }
            if length > 0 {
                RoundedRectangle(cornerRadius: min(Self.bar, length) / 2, style: .continuous).fill(ink.quietColor)
                    .frame(width: length, height: Self.bar).offset(x: start)
            }
        }
        .frame(width: column, height: Self.bar + 6, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func head(_ words: String, _ ink: FaceInk) -> some View {
        ink.label(words, style).lineLimit(1).accessibilityHidden(true)
    }

    @ViewBuilder private func label(_ row: PartFace.StatusTable.Row) -> some View {
        if row.named == nil { cell(row.label ?? "") } else {
            FaceWords.text(row.label ?? "", row.named, "label").lineLimit(1).truncationMode(.middle)
        }
    }

    @ViewBuilder private func cell(_ words: String) -> some View {
        let name = Self.name(words)
        let text = Text(name ?? words).lineLimit(1).truncationMode(.middle)
        if name != nil { text.help(words) } else { text }
    }

    @ViewBuilder private func value(_ row: PartFace.StatusTable.Row, places: Int?, _ ink: FaceInk) -> some View {
        let given = row.value?.doubleValue.flatMap { number in places.map { number.formatted(.number.precision(.fractionLength($0))) } }
        let text = Group {
            if let given { Text(given) }
            else if let figure = row.figure { cell(figure) }
            else { Text(row.status?.title ?? "No value") }
        }
        .font(style.value).lineLimit(1)
        .contentTransition(.numericText(value: row.value?.doubleValue ?? 0))
        let dimmed = (row.stale != nil || table.stale != nil) && contrast != .increased
        if let status = row.status, status != .calm {
            let hue = style.inks.ink(status)
            let worn = dimmed ? AnyShapeStyle(hue.secondary) : AnyShapeStyle(hue)
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
                if row.value != nil || row.figure != nil { Text(status.title).font(style.caption.weight(.medium)).lineLimit(1) }
                text
            }
            .foregroundStyle(worn)
        } else {
            text.foregroundStyle(dimmed || row.figure == nil ? ink.quiet : AnyShapeStyle(.primary))
        }
    }

    static func name(_ words: String) -> String? {
        guard PartFace.StatusTable.isPath(words) else { return nil }
        let name = (words as NSString).lastPathComponent
        return name.isEmpty || name == words || name == "/" ? nil : name
    }

    private func spoken(_ row: PartFace.StatusTable.Row) -> String {
        [row.label, row.figure ?? "No value", row.status?.words, FaceStaleNote.words(row.stale)].compactMap { $0 }.joined(separator: ", ")
    }
}
