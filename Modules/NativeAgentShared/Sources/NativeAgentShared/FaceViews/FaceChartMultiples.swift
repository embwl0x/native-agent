import Charts
import Foundation
import SwiftUI
// Blueprint: | `FaceChartMultiples.swift` | A line or point chart's small multiples (`multiples:true`): each series its own small chart in rows of equal cells, each cell at least 132 points wide after the row's measured scale column and the gaps (columns: the most that fit, at most 4; a count that divides the series evenly when one fits, so 2, 3, 4 and 6 fill whole rows; else one column for 3 or fewer; else the fewest rows that fit, the series spread over them as evenly as can be, the longer rows first, so 7 in rows of 3 read 3, 2, 2 and in rows of 4 read 4, 3; a shorter row keeps the cells' width), every one on the same y scale (every series' values and bands and the references' heights) and the same x scale (on a numeric x one extent over every series and reference, a single x widened so it keeps its place; on a labelled x every label of every series in first-seen order, so the same label lines up in every cell); the x kind read from the points, else from the references' x, so a labelled reference on empty bound series still draws; each headed by its name in the family's label (cut at its end) and, at its trailing end in the door's value type, semibold and primary and never cut, its value at the pointed x, or "none" in quiet caption when it has no point at that exact x, else its latest value (at the greatest x on a numeric x, the last given on a labelled one); drawn as a line in its ink (the lead ink, its picked hue, or grey beside a highlighted one) with a point where the series has one point, or as points, its uncertainty bands drawn by `FaceChartBands`; the chart's reference lines, bands, x lines and x ranges drawn in every cell, the labels the agent gave them set by `FaceChartNotes` so none sits on another; faint gridlines at the shared scale's ends unless the chart says grid:false, and the scale's two ends once per row beside its last cell in quiet caption, each stated exactly as a reading is and centred on its gridline, the pair spoken as the shared scale from one to the other; no x axis; the pointed x (the nearest x any series holds, shared with the chart's link) a rule in every cell; each mark speaking its series, x, y and band |

struct FaceChartMultiples: View {
    private struct Mark<X: Plottable>: Identifiable {
        let id: Int
        let x: X
        let y: Double
        let low: Double?
        let high: Double?
    }

    static let height: CGFloat = 64
    static let narrowest: CGFloat = 132
    static let most = 4

    let chart: PartFace.Chart
    let names: FaceChartNames
    let colours: [Color]
    @Binding var pointedX: Double?
    @Binding var pointedLabel: String?
    @Binding var near: FaceChartSpot?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var plots = (0..<PartFace.Chart.seriesLimit).map { _ in FaceChartPlot() }
    @State private var width: CGFloat = 0
    @State private var scaleWidth: CGFloat = 0

    private var ink: FaceInk { FaceInk(style, quiet: quietInk, contrast: contrast) }
    private var numeric: Bool { chart.numeric }
    private var xName: String { chart.x ?? "x" }
    private var yName: String { chart.y ?? "y" }
    private var references: [PartFace.Chart.Reference] { (chart.references ?? []).filter { $0.at == nil } }

    private var span: ClosedRange<Double> {
        let values = chart.series.flatMap { $0.points.flatMap { [$0.y, $0.low, $0.high].compactMap { $0 } } }
        let marked = references.flatMap { [$0.y, $0.from, $0.to].compactMap { $0 } }
        return FaceChartScale.extent(values + marked)
    }

    private var across: ClosedRange<Double> {
        let xs = chart.series.flatMap { $0.points.compactMap(\.x.numeric) }
        let marked = references.flatMap { [$0.x?.numeric] + ($0.span ?? []).map(\.numeric) }.compactMap { $0 }
        return FaceChartScale.extent(xs + marked)
    }

    private var labels: [String] {
        var seen = Set<String>()
        let all = chart.series.flatMap { $0.points.map(\.x.words) } + references.flatMap { [$0.x?.words].compactMap { $0 } + ($0.span ?? []).map(\.words) }
        return all.filter { seen.insert($0).inserted }
    }

    private var fit: Int {
        guard width > 0 else { return Self.most }
        return max(1, min(Self.most, Int(max(0, width - scaleWidth) / (Self.narrowest + NativeAgentSpacing.md))))
    }

    private func layout(_ count: Int) -> (across: Int, rows: [[Int]]) {
        let fit = self.fit
        let sizes: [Int]
        if count <= 1 {
            sizes = [count]
        } else if let even = stride(from: min(fit, count), through: 2, by: -1).first(where: { count % $0 == 0 }) {
            sizes = Array(repeating: even, count: count / even)
        } else if fit < 2 || count <= 3 {
            sizes = Array(repeating: 1, count: count)
        } else {
            let lines = (count + fit - 1) / fit
            sizes = (0..<lines).map { count / lines + ($0 < count % lines ? 1 : 0) }
        }
        var rows: [[Int]] = [], start = 0
        for size in sizes {
            rows.append(Array(start..<(start + size)))
            start += size
        }
        return (max(1, sizes.max() ?? 1), rows)
    }

    var body: some View {
        let span = self.span
        let laid = layout(chart.series.count), across = laid.across
        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
            ForEach(laid.rows, id: \.self) { row in
                HStack(alignment: .bottom, spacing: NativeAgentSpacing.md) {
                    ForEach(row, id: \.self) { index in
                        cell(index, span: span).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    scale(span)
                    ForEach(0..<(across - row.count), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func cell(_ index: Int, span: ClosedRange<Double>) -> some View {
        let series = chart.series[index]
        return VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.xs) {
                ink.label(series.name, style).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: NativeAgentSpacing.xs)
                reading(series).fixedSize().layoutPriority(1)
            }
            small(series, index: index, span: span)
                .frame(height: Self.height)
                .modifier(FaceChartSense(link: chart.link, near: $near) {
                    plots[index].spot(under: $0, of: chart, names, chart.mark == "point" ? .points : .lines, series: index)
                })
        }
        .opacity(FaceChartShade(names, pointed: attention?.name, each: false, raised: contrast == .increased).clear(series.name, nil))
        .contentShape(Rectangle())
    }

    private func scale(_ span: ClosedRange<Double>) -> some View {
        let top = PartFace.amount(span.upperBound), bottom = PartFace.amount(span.lowerBound)
        func tick(_ words: String) -> some View {
            Text(words).font(style.caption.monospacedDigit()).foregroundStyle(ink.quiet).lineLimit(1).fixedSize()
        }
        return VStack(alignment: .leading, spacing: 0) { tick(top); tick(bottom) }
            .hidden()
            .frame(height: Self.height, alignment: .top)
            .overlay(alignment: .topLeading) { tick(top).alignmentGuide(.top) { $0[VerticalAlignment.center] } }
            .overlay(alignment: .bottomLeading) { tick(bottom).alignmentGuide(.bottom) { $0[VerticalAlignment.center] } }
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scaleWidth = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Shared " + yName + " scale"))
            .accessibilityValue(Text("from " + bottom + " to " + top))
    }

    private func found(_ series: PartFace.Chart.Series) -> PartFace.Chart.Point? {
        let finite = series.points.filter(\.y.isFinite)
        if let x = pointedX { return finite.first { $0.x.numeric == x } }
        if let x = pointedLabel { return finite.first { $0.x.words == x } }
        guard numeric else { return finite.last }
        return finite.filter { $0.x.numeric?.isFinite == true }.max { ($0.x.numeric ?? 0) < ($1.x.numeric ?? 0) }
    }

    @ViewBuilder private func reading(_ series: PartFace.Chart.Series) -> some View {
        let pointed = pointedX != nil || pointedLabel != nil
        if let found = found(series) {
            Text(PartFace.amount(found.y)).font(style.value.weight(.semibold)).foregroundStyle(.primary)
                .lineLimit(1).contentTransition(.numericText(value: found.y))
        } else if pointed {
            Text("none").font(style.caption).foregroundStyle(ink.quiet).lineLimit(1)
        }
    }

    @ViewBuilder private func small(_ series: PartFace.Chart.Series, index: Int, span: ClosedRange<Double>) -> some View {
        let ink = self.ink, colour = index < colours.count ? colours[index] : ink.lead
        let lone = series.points.filter(\.y.isFinite).count == 1
        if numeric {
            let marks = series.points.enumerated().compactMap { place, point in
                point.x.numeric.flatMap { $0.isFinite && point.y.isFinite ? Mark(id: place, x: $0, y: point.y, low: point.low, high: point.high) : nil }
            }
            Chart {
                ForEach(Array(references.enumerated()), id: \.offset) { _, reference in placed(reference, x: { $0.numeric }) }
                ForEach(marks) { mark($0, series.name, colour, lone: lone) }
                if let x = pointedX { RuleMark(x: .value(xName, x)).foregroundStyle(ink.rule).lineStyle(StrokeStyle(lineWidth: FaceInk.rule)) }
            }
            .chartXScale(domain: across)
            .chartXSelection(value: $pointedX)
            .chartBackground { proxy in bands(marks, colour: colour, proxy: proxy) }
            .chartOverlay { proxy in notes(proxy, index: index, x: { $0.numeric }) }
            .modifier(Scaled(span: span, ink: ink, grid: chart.grid != false))
        } else {
            let marks = series.points.enumerated().compactMap { place, point in
                point.y.isFinite ? Mark(id: place, x: point.x.words, y: point.y, low: point.low, high: point.high) : nil
            }
            Chart {
                ForEach(Array(references.enumerated()), id: \.offset) { _, reference in placed(reference, x: { Optional($0.words) }) }
                ForEach(marks) { mark($0, series.name, colour, lone: lone) }
                if let x = pointedLabel { RuleMark(x: .value(xName, x)).foregroundStyle(ink.rule).lineStyle(StrokeStyle(lineWidth: FaceInk.rule)) }
            }
            .chartXScale(domain: labels)
            .chartXSelection(value: $pointedLabel)
            .chartBackground { proxy in bands(marks, colour: colour, proxy: proxy) }
            .chartOverlay { proxy in notes(proxy, index: index, x: { Optional($0.words) }) }
            .modifier(Scaled(span: span, ink: ink, grid: chart.grid != false))
        }
    }

    private func bands<X: Plottable>(_ marks: [Mark<X>], colour: Color, proxy: ChartProxy) -> some View {
        GeometryReader { geometry in
            if FaceChartView.banding(chart), marks.contains(where: { $0.low != nil && $0.high != nil }), let frame = proxy.plotFrame {
                let plot = geometry[frame]
                FaceChartBands(runs: FaceChartBands.runs(marks.map { (series: 0, x: $0.x, low: $0.low, high: $0.high) }, colours: [colour], fallback: colour,
                                                         proxy: proxy, origin: plot.origin), plot: plot)
            }
        }
    }

    private func notes<X: Plottable>(_ proxy: ChartProxy, index: Int, x pick: @escaping (PartFace.Chart.X) -> X?) -> some View {
        GeometryReader { geometry in
            if let frame = proxy.plotFrame {
                let plot = geometry[frame]
                let _ = plots[index].keep(proxy, plot)
                FaceChartNotes(proxy: proxy, notes: FaceChartNotes.notes(references, x: pick, proxy: proxy, origin: plot.origin, ink: ink, labelledOnly: true),
                               plot: plot, yielding: false)
            }
        }
    }

    @ChartContentBuilder private func placed<X: Plottable>(_ reference: PartFace.Chart.Reference,
                                                           x pick: (PartFace.Chart.X) -> X?) -> some ChartContent {
        let tint = reference.tone == "accent" ? ink.lead : ink.status(reference.tone) ?? ink.rule
        let rule = StrokeStyle(lineWidth: FaceInk.rule, dash: [4, 3])
        if let ends = reference.span, ends.count == 2, let from = pick(ends[0]), let to = pick(ends[1]) {
            RectangleMark(xStart: .value(xName, from), xEnd: .value(xName, to)).foregroundStyle(tint.opacity(0.1))
        } else if let y = reference.y, y.isFinite {
            RuleMark(y: .value(yName, y)).foregroundStyle(tint).lineStyle(rule)
        } else if let from = reference.from, let to = reference.to, from.isFinite, to.isFinite {
            RectangleMark(yStart: .value(yName, from), yEnd: .value(yName, to)).foregroundStyle(tint.opacity(0.1))
        } else if let x = reference.x.flatMap(pick) {
            RuleMark(x: .value(xName, x)).foregroundStyle(tint).lineStyle(rule)
        } else {
            RuleMark(y: .value(yName, span.lowerBound)).foregroundStyle(Color.clear)
        }
    }

    @ChartContentBuilder private func mark<X: Plottable>(_ mark: Mark<X>, _ name: String, _ colour: Color, lone: Bool) -> some ChartContent {
        let x = PlottableValue<X>.value(xName, mark.x), y = PlottableValue<Double>.value(yName, mark.y)
        let shown = (mark.x as? Double).map(PartFace.amount) ?? (mark.x as? String) ?? ""
        let band = mark.low.flatMap { low in mark.high.map { ", from " + PartFace.amount(low) + " to " + PartFace.amount($0) } } ?? ""
        let said = xName + " " + shown + ", " + yName + " " + PartFace.amount(mark.y) + band
        if chart.mark == "point" || lone {
            PointMark(x: x, y: y).symbolSize(lone ? 24 : 16).foregroundStyle(colour)
                .accessibilityLabel(name).accessibilityValue(said)
        } else {
            LineMark(x: x, y: y).interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: FaceInk.fine, lineCap: .round, lineJoin: .round)).foregroundStyle(colour)
                .accessibilityLabel(name).accessibilityValue(said)
        }
    }

    private struct Scaled: ViewModifier {
        let span: ClosedRange<Double>
        let ink: FaceInk
        let grid: Bool

        func body(content: Content) -> some View {
            content
                .chartYScale(domain: span)
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .trailing, values: [span.lowerBound, span.upperBound]) { _ in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: FaceInk.hairline)).foregroundStyle(grid ? ink.grid : .clear)
                    }
                }
                .chartLegend(.hidden)
        }
    }
}
