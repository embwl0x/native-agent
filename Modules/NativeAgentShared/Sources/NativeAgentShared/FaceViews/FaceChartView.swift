import Charts
import Foundation
import SwiftUI
// Blueprint: | `FaceChartView.swift` | A chart block drawn with Swift Charts on the door's caption type: smooth round-capped lines, rounded bars stacked, grouped or normalized, areas fading down under their line, points, a sector ring of parts with its total on the door's figure type over its words in caption type, the pair centred in the ring and scaled down together by one factor when it would not fit inside the hole, and a cell grid handed to `FaceCellGrid`; one series in the primary ink and several, or a ring's parts, each in its own categorical hue, never a status colour or the teal, `accent` drawing in the primary ink and only good, warn and bad in theirs; faint hairline gridlines and tick labels with steady digits held off the plot, ticks on a numeric x stepped in bounded count whatever its span, each axis's name at its own end of its axis in the labels' caption type, every secondary word in the door's named quiet ink, the legend where it is asked or several series need it, a numeric x spanning the data's extent with its last x labelled, reference lines and bands with a small label on a chip of the window's ground (above a line across at its leading end) kept inside the chart, and a rule at the pointed x with the values there, one stale note beneath when a bound read is stale, the pointed x the view's own |

struct FaceChartView: View {
    private struct Plot<X: Plottable>: Identifiable {
        let id: Int
        let series: String
        let x: X
        let y: Double
    }

    private struct Placed<X: Plottable>: Identifiable {
        let id: Int
        let reference: PartFace.Chart.Reference
        let x: X?
    }

    private static let height: CGFloat = 200
    private static let line = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
    private static let hairline = StrokeStyle(lineWidth: 0.5)
    private static let hole: CGFloat = 0.56

    let chart: PartFace.Chart
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @State private var centre: CGSize = .zero
    @State private var pointedX: Double?
    @State private var pointedLabel: String?

    private var xName: String { chart.x ?? "x" }
    private var yName: String { chart.y ?? "y" }
    private var pointCount: Int { chart.series.reduce(0) { $0 + $1.points.count } }
    private var single: Bool { chart.series.count == 1 }
    private var cells: Bool { chart.mark == "cell" }
    private var parted: Bool { chart.mark == "sector" || cells }
    private var legend: Bool { chart.legend ?? (!single || parted) }
    private var faint: Color { Color.primary.opacity(chart.grid == false || parted ? 0 : 0.1) }
    private var xs: [Double] { chart.series.flatMap { $0.points.compactMap(\.x.numeric) } }
    private var numeric: Bool { xs.count == pointCount && !cells }
    private var ink: Color { .primary }
    private var small: Font { style.caption }
    private var names: [String] { Self.distinct(chart.series.map(\.name)) }
    private var quiet: AnyShapeStyle { quietInk.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary) }

    private var stacking: MarkStackingMethod {
        switch chart.stack {
        case "grouped": .unstacked
        case "normalized": .normalized
        default: .standard
        }
    }

    private var xExtent: ClosedRange<Double> {
        let all = xs + (chart.references ?? []).compactMap { $0.x?.numeric }
        guard let low = all.min(), let high = all.max() else { return 0...1 }
        guard high > low else { return (low - 1)...(high + 1) }
        guard chart.mark == "bar" else { return low...high }
        let sorted = Set(all).sorted()
        let gap = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.min() ?? 0
        return (low - gap / 2)...(high + gap / 2)
    }

    private var xTicks: [Double] {
        guard let low = xs.min(), let high = xs.max(), high > low else { return Array(Set(xs)) }
        let wanted = chart.ticks?.x ?? 5
        let raw = (high - low) / Double(wanted)
        let unit = pow(10, log10(raw).rounded(.down)), scaled = raw / unit
        let step = unit * (scaled <= 1 ? 1 : scaled <= 2 ? 2 : scaled <= 5 ? 5 : 10)
        let first = (low / step).rounded(.up) * step
        guard step.isFinite, step > 0, first.isFinite else { return [low, high] }
        var ticks = (0...wanted * 2).map { first + Double($0) * step }.filter { $0 <= high }
        if let last = ticks.last, high - last < step / 2 { ticks.removeLast() }
        return ticks + [high]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            Group {
                if chart.mark == "sector" { sector.frame(height: Self.height) }
                else if cells { FaceCellGrid(chart: chart, legend: legend) }
                else { axes.frame(height: Self.height) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            FaceStaleNote(stale: chart.stale)
        }
        .padding(style.insets)
    }

    private var axes: some View {
        let tick = Color.primary.opacity(0.2)
        return drawn
            .chartXAxis {
                if numeric {
                    AxisMarks(position: .bottom, values: xTicks) { value in
                        AxisGridLine(stroke: Self.hairline).foregroundStyle(faint)
                        AxisTick(stroke: Self.hairline).foregroundStyle(tick)
                        AxisValueLabel(anchor: value.index == value.count - 1 ? .topTrailing : nil, collisionResolution: .disabled,
                                       verticalSpacing: NativeAgentSpacing.xs)
                            .font(small.monospacedDigit()).foregroundStyle(quiet)
                    }
                } else {
                    AxisMarks(position: .bottom, values: .automatic(desiredCount: chart.ticks?.x)) { _ in
                        AxisGridLine(stroke: Self.hairline).foregroundStyle(faint)
                        AxisTick(stroke: Self.hairline).foregroundStyle(tick)
                        AxisValueLabel(verticalSpacing: NativeAgentSpacing.xs).font(small.monospacedDigit()).foregroundStyle(quiet)
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: chart.ticks?.y)) { _ in
                    AxisGridLine(stroke: Self.hairline).foregroundStyle(faint)
                    AxisValueLabel(horizontalSpacing: NativeAgentSpacing.xs).font(small.monospacedDigit()).foregroundStyle(quiet)
                }
            }
            .chartXAxisLabel(position: .bottom, alignment: .trailing, spacing: NativeAgentSpacing.xs) { axisName(chart.x) }
            .chartYAxisLabel(position: .top, alignment: .trailing, spacing: NativeAgentSpacing.xs) { axisName(chart.y) }
    }

    private func key(_ labels: [String], down: Bool) -> some View {
        let hues = FaceTone.series(labels.count)
        let marks = ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
            HStack(spacing: NativeAgentSpacing.xs) {
                Circle().fill(hues[index]).frame(width: 7, height: 7)
                Text(label).font(small).foregroundStyle(quiet).lineLimit(1)
            }
        }
        return ViewThatFits(in: .horizontal) {
            if !down { HStack(spacing: NativeAgentSpacing.md) { marks } }
            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) { marks }
        }
    }

    @ViewBuilder private func axisName(_ name: String?) -> some View {
        if let name { Text(name).font(small.weight(.medium)).foregroundStyle(quiet).lineLimit(1) }
    }

    private var sector: some View {
        let parts: [Plot<String>] = plots { Optional($0.words) }
        let total = parts.reduce(0) { $0 + $1.y }
        let labels = Self.distinct(parts.map(\.x))
        return Chart(parts) { part in
            SectorMark(angle: .value(yName, part.y), innerRadius: .ratio(0.62), angularInset: 1.5)
                .cornerRadius(3)
                .foregroundStyle(by: .value(xName, part.x))
        }
        .chartForegroundStyleScale(domain: labels, range: FaceTone.series(labels.count))
        .chartLegend(position: .trailing, alignment: .center, spacing: NativeAgentSpacing.lg) { if legend { key(labels, down: true) } }
        .chartBackground { proxy in
            GeometryReader { geometry in
                if let frame = proxy.plotFrame {
                    let plot = geometry[frame]
                    let room = min(plot.width, plot.height) * Self.hole, across = hypot(centre.width, centre.height)
                    VStack(spacing: 0) {
                        Text(total.formatted(.number.precision(.fractionLength(0...1)))).font(style.figure.monospacedDigit())
                        if let y = chart.y { Text(y).font(small).foregroundStyle(quiet) }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { centre = $0 }
                    .scaleEffect(across > room && room > 0 ? room / across : 1)
                    .position(x: plot.midX, y: plot.midY)
                }
            }
        }
    }

    @ViewBuilder private var drawn: some View {
        if single, let only = names.first {
            plotted.chartLegend(legend ? .visible : .hidden).chartForegroundStyleScale([only: ink])
        } else {
            plotted.chartForegroundStyleScale(domain: names, range: FaceTone.series(names.count))
                .chartLegend(position: .bottom, alignment: .leading, spacing: NativeAgentSpacing.sm) { if legend { key(names, down: false) } }
        }
    }

    @ViewBuilder private var plotted: some View {
        if numeric {
            let numbers: [Plot<Double>] = plots { $0.numeric }
            let placed: [Placed<Double>] = references { $0.numeric }
            Chart {
                ForEach(numbers) { mark($0) }
                ForEach(placed) { reference($0) }
                if let x = pointedX.flatMap(nearest) { crosshair(x, words: PartFace.amount(x)) { $0.numeric == x } }
            }
            .chartXScale(domain: xExtent)
            .chartXSelection(value: $pointedX)
        } else {
            let labels: [Plot<String>] = plots { Optional($0.words) }
            let placed: [Placed<String>] = references { Optional($0.words) }
            Chart {
                ForEach(labels) { mark($0) }
                ForEach(placed) { reference($0) }
                if let x = pointedLabel, labels.contains(where: { $0.x == x }) { crosshair(x, words: x) { $0.words == x } }
            }
            .chartXSelection(value: $pointedLabel)
        }
    }

    private func nearest(_ x: Double) -> Double? { xs.min { abs($0 - x) < abs($1 - x) } }

    @ChartContentBuilder private func crosshair<X: Plottable>(_ x: X, words: String, at: (PartFace.Chart.X) -> Bool) -> some ChartContent {
        let values = chart.series.compactMap { series in
            series.points.first { at($0.x) }.map { (chart.series.count > 1 ? series.name + " " : "") + PartFace.amount($0.y) }
        }
        RuleMark(x: .value(xName, x)).foregroundStyle(Color.primary.opacity(0.3)).lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(words).foregroundStyle(quiet)
                    Text(values.joined(separator: "\n")).monospacedDigit()
                }
                .font(small.weight(.medium))
                .padding(NativeAgentSpacing.xs)
                .background(.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
    }

    private func plots<X: Plottable>(_ pick: (PartFace.Chart.X) -> X?) -> [Plot<X>] {
        var plots: [Plot<X>] = []
        for series in chart.series {
            for point in series.points {
                guard let x = pick(point.x) else { continue }
                plots.append(Plot(id: plots.count, series: series.name, x: x, y: point.y))
            }
        }
        return plots
    }

    private func references<X: Plottable>(_ pick: (PartFace.Chart.X) -> X?) -> [Placed<X>] {
        var placed: [Placed<X>] = []
        for (index, reference) in (parted ? [] : chart.references ?? []).enumerated() {
            if reference.y != nil || (reference.from != nil && reference.to != nil) {
                placed.append(Placed(id: index, reference: reference, x: nil))
            } else if let x = reference.x.flatMap(pick) {
                placed.append(Placed(id: index, reference: reference, x: x))
            }
        }
        return placed
    }

    @ChartContentBuilder private func mark<X: Plottable>(_ plot: Plot<X>) -> some ChartContent {
        let x = PlottableValue<X>.value(xName, plot.x), y = PlottableValue<Double>.value(yName, plot.y)
        let series = PlottableValue<String>.value("Series", plot.series)
        if chart.mark == "bar" {
            if chart.stack == "grouped" {
                BarMark(x: x, y: y).cornerRadius(3).foregroundStyle(by: series).position(by: series)
            } else {
                BarMark(x: x, y: y, stacking: stacking).cornerRadius(single ? 3 : 1).foregroundStyle(by: series)
            }
        } else if chart.mark == "area" {
            if single {
                AreaMark(x: x, y: y).interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [ink.opacity(0.32), ink.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                LineMark(x: x, y: y).interpolationMethod(.monotone).lineStyle(Self.line).foregroundStyle(by: series)
            } else {
                AreaMark(x: x, y: y, stacking: stacking).interpolationMethod(.monotone).foregroundStyle(by: series)
                    .opacity(chart.stack == "grouped" ? 0.45 : 0.85)
            }
        } else if chart.mark == "point" {
            PointMark(x: x, y: y).symbolSize(36).foregroundStyle(by: series)
        } else {
            LineMark(x: x, y: y).interpolationMethod(.monotone).lineStyle(Self.line).foregroundStyle(by: series)
        }
    }

    @ChartContentBuilder private func reference<X: Plottable>(_ placed: Placed<X>) -> some ChartContent {
        let reference = placed.reference
        let ink = Self.ink(reference.tone)
        let rule = StrokeStyle(lineWidth: 1, dash: [4, 3])
        if let y = reference.y {
            RuleMark(y: .value(yName, y)).foregroundStyle(ink).lineStyle(rule)
                .annotation(position: .top, alignment: .leading, spacing: 2, overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .chart))) {
                    caption(reference.label ?? PartFace.amount(y), reference.tone)
                }
        } else if let from = reference.from, let to = reference.to {
            RectangleMark(yStart: .value(yName, from), yEnd: .value(yName, to)).foregroundStyle(ink.opacity(0.1))
                .annotation(position: .overlay, alignment: .topTrailing, spacing: 2) {
                    caption(reference.label ?? PartFace.amount(from) + "\u{2013}" + PartFace.amount(to), reference.tone).padding(2)
                }
        } else if let x = placed.x {
            RuleMark(x: .value(xName, x)).foregroundStyle(ink).lineStyle(rule)
                .annotation(position: .top, alignment: .center, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                    caption(reference.label ?? reference.x?.words ?? "", reference.tone)
                }
        } else {
            RuleMark(y: .value(yName, 0)).foregroundStyle(Color.clear)
        }
    }

    private func caption(_ words: String, _ tone: String?) -> some View {
        Text(words).font(small.weight(.medium))
            .foregroundStyle(tone == nil || tone == "secondary" ? quiet : AnyShapeStyle(Self.ink(tone)))
            .lineLimit(1)
            .padding(.horizontal, NativeAgentSpacing.xs)
            .padding(.vertical, 1)
            .background(.background, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private static func ink(_ tone: String?) -> Color {
        tone == "accent" ? .primary : FaceTone.status(tone) ?? Color.primary.opacity(0.45)
    }

    private static func distinct(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
    }
}
