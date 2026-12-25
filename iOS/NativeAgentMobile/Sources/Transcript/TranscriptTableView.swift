import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptTableView.swift` | The same table and selection in a phone reply and its sheet. A tap inspects the printed cell. Only Ask puts the reading in hand with its source message, block, row and column |

struct TranscriptTableOrigin: Equatable {
    let conversation: String
    let block: String

    func holding(_ row: Int, in contents: TranscriptTableContents, point: InHand.Point?) -> InHand {
        var held = InHand.row(row, cells: contents.plainRows[row], under: contents.plainHeader).pointing(at: point)
        held.session = conversation
        held.message = String(block.prefix { $0 != "#" })
        held.start?.block = block
        return held
    }
}

struct TranscriptReading: View {
    let held: InHand

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { reading.fixedSize(horizontal: true, vertical: false) }
            VStack(alignment: .leading, spacing: 0) { reading }
        }
        .font(.footnote)
    }

    @ViewBuilder private var reading: some View {
        Text(held.line).monospacedDigit()
        Button("Ask about this") { PhoneRoom.shared.ask(.about(held)) }
            .buttonStyle(.plain)
            .fontWeight(.semibold)
            .frame(minHeight: 44)
            .accessibilityValue(held.line)
    }
}

struct TranscriptTableView: View {
    let contents: TranscriptTableContents
    let look: TableLook
    let origin: TranscriptTableOrigin
    var turns: () -> Void = {}
    var resized: () -> Void = {}
    var opens: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            drawing
            if let selected { TranscriptReading(held: selected).padding(.horizontal, NativeAgentSpacing.md) }
        }
        .background(AlivePalette.quietFill, in: RoundedRectangle(cornerRadius: TranscriptMetrics.codeRadius, style: .continuous))
        .contentShape(Rectangle())
        .contextMenu { menu }
        .environment(\.layoutDirection, contents.layout)
        .onChange(of: look.charted) { resized() }
        .onChange(of: contents) { look.attention.letGo() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(look.charted && contents.chart != nil ? "Chart" : "Table")
        .accessibilityActions { menu }
    }

    private var selected: InHand? {
        guard let chart = contents.chart, let point = look.attention.heldPoint, let column = point.column,
              let row = chart.row(named: point.x), let cell = chart.point(row: row, column: column),
              cell.series == point.series, cell.value == point.value else { return nil }
        return origin.holding(row, in: contents, point: point)
    }

    private var drawing: some View {
        HStack(alignment: .top, spacing: 0) {
            ZStack(alignment: .topLeading) {
                if look.charted, let chart = contents.chart {
                    TableChartView(chart, sequence: Array(contents.rows.indices), selection: look.attention) { _ in menu }
                        .environment(\.askTableCell, { point in
                            guard let row = chart.row(named: point.x) else { return }
                            PhoneRoom.shared.ask(.about(origin.holding(row, in: contents, point: point)))
                        })
                        .phoneFaceStyle()
                        .padding(.vertical, NativeAgentSpacing.sm)
                        .transition(NativeAgentMotion.fade)
                } else {
                    table.transition(NativeAgentMotion.fade)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 0) {
                if let opens { TranscriptOpenKey(opens: opens) }
                if let chart = contents.chart {
                    Button(action: turn) {
                        Image(systemName: look.charted ? "tablecells" : chart.symbol)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(AlivePalette.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(turning)
                }
            }
        }
    }

    private var turning: String { look.charted ? "Show as table" : "Show as chart" }

    @ViewBuilder private var menu: some View {
        if let selected { Button("Ask about this") { PhoneRoom.shared.ask(.about(selected)) } }
        if let opens { Button("Open", action: opens) }
        if contents.chart != nil { Button(turning, action: turn) }
    }

    private func turn() {
        turns()
        withAnimation(NativeAgentMotion.quick) { look.charted.toggle() }
    }

    private var table: some View {
        let columns = Array(contents.header.indices)
        return ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: true) {
                grid(columns)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: look.attention.heldPoint, initial: true) { _, point in
                if let column = point?.column { reader.scrollTo(column, anchor: .center) }
            }
        }
    }

    private func grid(_ columns: [Int]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: NativeAgentSpacing.sm, verticalSpacing: 0) {
            GridRow {
                ForEach(columns, id: \.self) { column in
                    cell(contents.header[column], column: column)
                        .id(column)
                        .accessibilityLabel(contents.columnName(column))
                        .accessibilityAddTraits(.isHeader)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AlivePalette.secondary)
                        .padding(.vertical, NativeAgentSpacing.xs)
                }
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(contents.rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(columns, id: \.self) { column in
                        entry(row, column)
                    }
                }
            }
        }
        .padding(NativeAgentSpacing.md)
    }

    @ViewBuilder private func entry(_ row: Int, _ column: Int) -> some View {
        let point = contents.chart?.point(row: row, column: column)
        let marked = point != nil && point == look.attention.heldPoint
        let text = cell(contents.rows[row][column], column: column)
            .font(.subheadline)
            .foregroundStyle(AlivePalette.text)
            .padding(.vertical, NativeAgentSpacing.xs)
            .contentShape(Rectangle())
            .contextMenu { ask(row, point) }
            .accessibilityActions { ask(row, point) }
        if let point {
            text.background(marked ? AlivePalette.softFill : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .onTapGesture { look.select(point) }
                .accessibilityLabel(point.line)
                .accessibilityAddTraits(marked ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { look.select(point) }
        } else { text.accessibilityLabel(contents.cellReading(row, column)) }
    }

    private func ask(_ row: Int, _ point: InHand.Point?) -> some View {
        Button(point == nil ? "Ask about this row" : "Ask about this") {
            PhoneRoom.shared.ask(.about(origin.holding(row, in: contents, point: point)))
        }
    }

    private func cell(_ text: AttributedString, column: Int) -> some View {
        let align = contents.aligns[column]
        let horizontal: HorizontalAlignment = align == .trailing ? .trailing : align == .center ? .center : .leading
        return TranscriptTableCellLayout(maxWidth: 220, alignment: horizontal) {
            Text(text)
                .multilineTextAlignment(align == .trailing ? .trailing : align == .center ? .center : .leading)
        }
        .gridColumnAlignment(horizontal)
    }
}

private struct TranscriptTableCellLayout: Layout {
    let maxWidth: CGFloat
    let alignment: HorizontalAlignment

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let cap = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        let fit = child.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
        return CGSize(width: min(cap, fit.width), height: fit.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let (x, anchor): (CGFloat, UnitPoint) = switch alignment {
        case .trailing: (bounds.maxX, .topTrailing)
        case .center: (bounds.midX, .top)
        default: (bounds.minX, .topLeading)
        }
        child.place(at: CGPoint(x: x, y: bounds.minY), anchor: anchor, proposal: ProposedViewSize(bounds.size))
    }
}
