import Foundation
import SwiftUI
// Blueprint: | `FaceStatusTableView.swift` | A status table block on one grid: its column headers in tertiary caption type on the rows' own columns when it has them, then rows of a label in secondary ink and a value on the trailing column (a file path in either drawn as its name, the whole path its tooltip, long words cut in the middle), a numeric column in steady digits at one precision (the most decimals any cell has, at most one) with a quiet bar under each row as long as its magnitude's share of the column's largest, a calm row in neutral ink and a trouble or needsYou status as its value's ink inside the door's status well, said in words where there is no value, a plain "No rows" when empty, a value dimmed (a status ink to its own secondary level) when its row or the whole list is stale, unless contrast is raised, and one stale note for the table, changes easing on the door's glide (still under Reduce Motion), and the table spoken row by row |

struct FaceStatusTableView: View {
    private static let bar: CGFloat = 2

    let table: PartFace.StatusTable
    @Environment(\.faceStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let rows = table.rows ?? []
        let numbers = rows.compactMap { $0.value?.doubleValue }
        let numeric = !numbers.isEmpty && rows.allSatisfy { $0.value == nil || $0.value?.doubleValue != nil }
        let places = numbers.contains { $0.rounded() != $0 } ? 1 : 0
        let top = numbers.map(abs).max() ?? 0
        let measured = numeric && top > 0
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            if rows.isEmpty {
                Text("No rows").font(style.detail).foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: NativeAgentSpacing.md, verticalSpacing: NativeAgentSpacing.sm) {
                    if let columns = table.columns, !columns.isEmpty {
                        GridRow {
                            head(columns[0]).frame(maxWidth: .infinity, alignment: .leading)
                            head(columns.count > 1 ? columns[1] : "").gridColumnAlignment(.trailing)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            cell(row.label ?? "").font(style.detail).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            value(row, places: numeric ? places : nil).gridColumnAlignment(.trailing)
                        }
                        if measured, let number = row.value?.doubleValue {
                            GridRow {
                                GeometryReader { proxy in
                                    Capsule().fill(.foreground.opacity(0.22)).frame(width: proxy.size.width * CGFloat(abs(number) / top))
                                }
                                .frame(height: Self.bar)
                                .padding(.top, NativeAgentSpacing.xs - NativeAgentSpacing.sm)
                                .gridCellColumns(2)
                                .accessibilityHidden(true)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(rows.map(spoken).joined(separator: "; ")))
            }
            FaceStaleNote(stale: FaceStaleNote.merged([table.stale] + rows.map(\.stale)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(style.insets)
        .animation(Animation.respecting(.smooth(duration: style.glide), reduceMotion: reduceMotion), value: table)
    }

    private func head(_ words: String) -> some View {
        Text(words).font(style.caption).foregroundStyle(.secondary).lineLimit(1).accessibilityHidden(true)
    }

    @ViewBuilder private func cell(_ words: String) -> some View {
        let name = Self.name(words)
        let text = Text(name ?? words).lineLimit(1).truncationMode(.middle)
        if name != nil { text.help(words) } else { text }
    }

    @ViewBuilder private func value(_ row: PartFace.StatusTable.Row, places: Int?) -> some View {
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
            let ink = style.inks.ink(status)
            style.well(AnyView(text.foregroundStyle(dimmed ? AnyShapeStyle(ink.secondary) : AnyShapeStyle(ink))))
        } else {
            text.foregroundStyle(dimmed || row.figure == nil ? .secondary : .primary)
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
