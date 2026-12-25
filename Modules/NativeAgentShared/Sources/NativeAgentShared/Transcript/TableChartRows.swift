import SwiftUI
// Blueprint: | `TableChartRows.swift` | A table's names as lying bars: a row for each, every amount's own words at its bar's end and a blank left as its words with no bar, measures side by side where they fit and one under another where they do not, one too wide for its place scrolling sideways as a wide table does; each amount has its own target (`FaceNamedTarget`) with the printed cell, and the row name says where it is drawn when it is gone to |

struct TableChartRows: View {
    let chart: TableChart
    let rows: [Int]
    let sought: Int?
    let landed: (Int, CGRect) -> Void
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if chart.measures.count > 1 {
                ViewThatFits(in: .horizontal) {
                    drawn(chart.measures)
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                        ForEach(chart.measures.indices, id: \.self) { fitted([chart.measures[$0]]) }
                    }
                }
            } else { fitted(chart.measures) }
        }
        .padding(style.insets)
    }

    private func fitted(_ measures: [TableChart.Measure]) -> some View {
        ViewThatFits(in: .horizontal) {
            drawn(measures)
            ScrollView(.horizontal) { drawn(measures).padding(.bottom, NativeAgentSpacing.xs) }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    private func drawn(_ measures: [TableChart.Measure]) -> some View {
        let ink = FaceInk(style, quiet: quietInk, contrast: contrast)
        return TableChartLayout(rows: rows.count, scales: measures.map { Self.scale($0) }) {
            ForEach(measures.indices, id: \.self) { index in
                heading(measures[index], ink).layoutValue(key: TableChartPart.self, value: .heading(measure: index))
                Rectangle().fill(ink.rule).accessibilityHidden(true)
                    .layoutValue(key: TableChartPart.self, value: .zero(measure: index))
            }
            ForEach(Array(rows.enumerated()), id: \.element) { place, row in
                line(place, row, measures, ink)
            }
        }
    }

    @ViewBuilder private func line(_ place: Int, _ row: Int, _ measures: [TableChart.Measure], _ ink: FaceInk) -> some View {
        let name = chart.names[row] ?? ""
        Text(name).font(style.caption).lineLimit(2).truncationMode(.tail)
            .accessibilityLabel(name)
            .background { if row == sought { TableChartLanding(row: row, landed: landed) } }
            .modifier(TableChartShade(name: name))
            .layoutValue(key: TableChartPart.self, value: .name(row: place))
        ForEach(measures.indices, id: \.self) { index in
            let series = measures[index].series
            ForEach(series.indices, id: \.self) { line in
                let value = series[line].values[row]
                if let value {
                    bar(falls: value < 0).fill(series.count > 1 ? ink.hue(line) : ink.lead)
                        .accessibilityHidden(true)
                        .modifier(TableChartShade(name: name, column: series[line].column))
                        .layoutValue(key: TableChartPart.self, value: .bar(row: place, measure: index, line: line, value: value))
                }
                Text(chart.words(row, series[line].column)).font(style.caption.monospacedDigit())
                    .foregroundStyle(value == nil ? ink.quiet : AnyShapeStyle(.primary))
                    .lineLimit(1).fixedSize()
                    .accessibilityHidden(value != nil)
                    .accessibilityLabel(series[line].name + " blank")
                    .modifier(TableChartShade(name: name, column: series[line].column))
                    .layoutValue(key: TableChartPart.self, value: .words(row: place, measure: index, line: line, value: value))
                if let point = chart.point(row: row, column: series[line].column) {
                    FaceNamedTarget(name: name, point: point)
                        .layoutValue(key: TableChartPart.self, value: .target(row: place, measure: index, line: line))
                }
            }
        }
    }

    @ViewBuilder private func heading(_ measure: TableChart.Measure, _ ink: FaceInk) -> some View {
        if measure.series.count > 1 {
            FaceChartKey(labels: measure.series.map(\.name), colours: measure.series.indices.map { ink.hue($0) }, swatch: .block, down: false)
        } else {
            ink.label(measure.series.first?.name ?? "", style).lineLimit(2)
        }
    }

    private func bar(falls: Bool) -> UnevenRoundedRectangle {
        let end = FaceInk.corner
        return UnevenRoundedRectangle(topLeadingRadius: falls ? end : 0, bottomLeadingRadius: falls ? end : 0,
                                      bottomTrailingRadius: falls ? 0 : end, topTrailingRadius: falls ? 0 : end, style: .continuous)
    }

    private static func scale(_ measure: TableChart.Measure) -> TableChartLayout.Scale {
        let values = measure.series.flatMap { $0.values.values }
        return TableChartLayout.Scale(low: min(0, values.min() ?? 0), high: max(0, values.max() ?? 0), lines: measure.series.count)
    }
}

private struct TableChartShade: ViewModifier {
    let name: String
    var column: Int?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let otherColumn = column.map { own in attention?.currentPoint?.column.map { $0 != own } ?? false } ?? false
        let recedes = attention?.name.map { $0 != name || otherColumn } ?? false
        content.animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion)) {
            $0.opacity(recedes ? contrast == .increased ? FaceAttention.recedesClearly : FaceAttention.recedes : 1)
        }
    }
}

struct TableChartLanding: View {
    let row: Int
    let landed: (Int, CGRect) -> Void

    var body: some View {
        Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FindMarks.space)) } action: { landed(row, $0) }
    }
}
