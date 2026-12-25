import Charts
import Foundation
import SwiftUI
// Blueprint: | `FaceChartView.swift` | A chart block drawn with Swift Charts in the family's inks on the door's caption type: smooth round-capped lines, each series after the first on its own dash (eight patterns, none repeated), rounded bars stacked, grouped or normalized on a zero baseline in the rule ink (stacked segments on one width parted by a thin seam in the label plate), areas fading down under their line (several stacked at a weight whose every boundary carries its series' line on its dash, grouped ones as a wash under each line), points each series in its own symbol, a series' uncertainty bands drawn behind its marks by `FaceChartBands` on a line, point, single or grouped area chart, a series' last point marked and a lone series' last value labelled on the label plate (the y scale padded to hold it inside the plot, so it never meets the axis name above), a sector ring of parts with its total on the door's figure type over its words in caption type, the pair centred in the ring and scaled down together by one factor when it would not fit inside the hole, its key beside the ring, or beneath it when the block is under 320 points wide so the ring keeps the width, a part worth 0 kept in the legend and the domain without a slice, a cell grid handed to `FaceCellGrid` and a line or point chart's small multiples to `FaceChartMultiples`; one series in the lead ink and several, or a ring's parts, in the inks' series palette, a series' picked ink (1 to 12) its palette place, a highlighted series keeping its hue on the full stroke while every other steps back to the muted greys (alternating two strengths, each 3:1 or more) on the fine stroke, its own dash and seams, drawn last only where nothing stacks, so stacked and grouped data keep their order; `accent` drawing in the lead ink and only good, warn and bad in their status inks; only horizontal gridlines, in the faint grid ink, and the zero line in the rule ink when the values cross it; tick labels with steady digits held off the plot, each given one place finer than the smallest step its axis can take (large numbers in short form only while that keeps them apart, years plain), a numeric x labelled at a round step chosen so its labels (the last x among them) never number more than asked or than one per 56 points of the block's width, a labelled x asking Swift Charts for about that many, each axis's name at its own end of its axis, every secondary word in the quiet ink; several lines (or grouped areas) named at their own ends (`FaceChartEnds`) while every name fits, else, or where the legend is asked, the key (`FaceChartKey`) beneath the plot; a numeric x spanning the data's and its references' extent through `FaceChartScale` (never overflowing) with its last x labelled, reference lines, bands, x ranges and callouts (a dot at the point), their labels set by `FaceChartNotes` so none sits on another and only movable labels stay up while the pointer rests; the pointer resting on the nearest x the chart holds, that one x shared through the face's `FaceAttention` with every chart naming the same link, or the x a name pointed at anywhere in the face stands at, what is not about that name receding, each showing a rule there with each series' value and band at that exact x on the plate at the plot's top inside it (or "no reading here"), a chart with no point at that x saying so on the plate; every value a reader asks for the exact value, or, when the chart's source wrote its values and places down (`FaceChartWords`), those very words, its axes in the same unit, its x labelled at the places it holds and a missing value a gap in the line; a ring's parts spoken with their share and a part worth 0 spoken from its legend row; non-finite values left out, and when nothing remains "Nothing to draw yet", inside the plot under the chart's own reference lines and bands when it declares them; changes easing on the door's glide (still under Reduce Motion), one stale note beneath when a bound read is stale; set from the block's top when a levelled row of columns makes the card taller |

struct FaceChartView: View {
    private struct Plot<X: Plottable>: Identifiable {
        let id: Int
        let series: String
        let index: Int
        let x: X
        let y: Double
        let low: Double?
        let high: Double?
        let words: String
        let run: Int
        var last = false
        var alone = false
    }

    private struct Edge<X: Plottable>: Identifiable {
        let id: Int
        let series: String
        let index: Int
        let x: X
        let top: Double
        let outer: Bool
    }

    private struct Placed<X: Plottable>: Identifiable {
        let id: Int
        let reference: PartFace.Chart.Reference
        let x: X?
        let to: X?
    }

    static let height: CGFloat = 200
    private static let hole: CGFloat = 0.62
    private static let dashes: [[CGFloat]] = [[], [6, 5], [0.01, 4.5], [8, 5, 0.01, 5], [2, 5], [14, 5], [0.01, 4.5, 0.01, 4.5, 8, 5],
                                              [8, 5, 8, 5, 0.01, 5]]
    private static let tickLength: CGFloat = 3
    private static let barWidth: MarkDimension = .ratio(0.7)
    private static let seamHeight: CGFloat = 1.5
    private static let tickRoom: CGFloat = 56
    private static let sideKey: CGFloat = 320
    private static let symbols: [BasicChartSymbolShape] = [.circle, .square, .triangle, .diamond, .pentagon, .plus, .cross, .asterisk]

    let chart: PartFace.Chart
    var drawing: String? = nil
    var written: FaceChartWords? = nil
    var tall: CGFloat = FaceChartView.height
    @Environment(\.chartHand) private var chartHand
    @Environment(\.faceStyle) private var style
    @Environment(\.faceSecondaryInk) private var quietInk
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @State private var centre: CGSize = .zero
    @State private var own: PartFace.Chart.X?
    @State private var near: FaceChartSpot?
    @State private var index = FaceChartIndex()
    @State private var plot = FaceChartPlot()
    @State private var collide = false
    @State private var width: CGFloat = 0
    @Environment(\.faceFillsRow) private var fills

    private var ink: FaceInk { FaceInk(style, quiet: quietInk, contrast: contrast) }
    private var xName: String { chart.x ?? "x" }
    private var yName: String { chart.y ?? "y" }
    private var single: Bool { chart.series.count == 1 }
    private var cells: Bool { chart.mark == "cell" }
    private var parted: Bool { chart.mark == "sector" || cells }
    private var lined: Bool { chart.mark == "line" || chart.mark == "area" || !Self.known(chart.mark) }
    private var multiples: Bool { chart.multiples == true && !single && PartFace.Chart.multiplied.contains(chart.mark) }
    private var gridded: Bool { chart.grid != false && !parted }
    private var xs: [Double] { chart.series.flatMap { $0.points.compactMap(\.x.numeric) }.filter(\.isFinite) }
    private var numeric: Bool { chart.numeric && !cells }
    private var small: Font { style.caption }
    private var names: [String] { Self.distinct(chart.series.map(\.name)) }
    private var ys: [Double] { chart.series.flatMap { $0.points.map(\.y) }.filter(\.isFinite) }
    private var highlight: String? { chart.highlight.flatMap { name in names.contains(name) && !single ? name : nil } }

    private var pointedXBinding: Binding<Double?> {
        Binding(get: { numeric ? pointed?.numeric : nil },
                set: { own = $0.flatMap { FaceChartScale.nearest($0, in: xs) }.map(PartFace.Chart.X.number) })
    }

    private var pointedLabelBinding: Binding<String?> {
        Binding(get: { numeric ? nil : pointed?.words }, set: { own = $0.flatMap { abouts.worded[$0] } })
    }

    private var pointed: PartFace.Chart.X? {
        own ?? chart.link.flatMap { attention?.x(on: $0) } ?? attention?.name.flatMap { abouts.places[$0] }
    }

    private var abouts: FaceChartNames { index.names(of: chart, written: written, drawing: drawing) }
    private var shade: FaceChartShade { FaceChartShade(abouts, pointed: attention?.name, each: !lined, raised: contrast == .increased) }

    private var layout: FaceChartPlot.Layout {
        if chart.mark == "point" { return .points }
        if unstacked { return .lines }
        return chart.stack == "grouped" ? .grouped : chart.stack == "normalized" ? .normalized : .stacked
    }

    private var pointedX: Double? { pointedXBinding.wrappedValue }
    private var pointedLabel: String? { pointedLabelBinding.wrappedValue }

    private var drawable: Bool {
        chart.mark == "sector" ? ys.contains { $0 > 0 } : !ys.isEmpty
    }

    private var referenced: Bool { !parted && !(chart.references ?? []).isEmpty }

    private var stackedBars: Bool { chart.mark == "bar" && !single && chart.stack != "grouped" }

    private var stackedAreas: Bool { chart.mark == "area" && !single && chart.stack != "grouped" }

    private var named: Bool { chart.legend == nil && !single && !multiples && lined && unstacked }

    private var keyed: Bool {
        guard !parted, !multiples else { return false }
        return chart.legend ?? (!single && (!named || collide))
    }

    private var colours: [Color] {
        let ink = self.ink, highlight = self.highlight
        return names.enumerated().map { index, name in
            if let highlight, name != highlight { return ink.muted(names.prefix(index).filter { $0 != highlight }.count) }
            if let pick = chart.series.first(where: { $0.name == name })?.ink, PartFace.Chart.inks.contains(pick) { return ink.hue(pick - 1) }
            return single || multiples ? ink.lead : ink.hue(index)
        }
    }

    private var swatch: FaceChartKey.Swatch {
        if chart.mark == "point" && !single { return .symbol }
        if chart.mark == "area" { return stackedAreas ? .area : .washed }
        if lined { return .line }
        return chart.mark == "sector" ? .dot : .block
    }

    private var yStep: Double {
        let marks = (chart.references ?? []).flatMap { [$0.y, $0.from, $0.to, $0.at?.y].compactMap { $0 } }
        let bands = chart.series.flatMap { $0.points.flatMap { [$0.low, $0.high].compactMap { $0 } } }
        let all = (ys + marks + bands).filter(\.isFinite)
        guard let low = all.min(), let high = all.max() else { return 1 }
        let span = high - low, size = max(abs(low), abs(high))
        let reach = span.isFinite && span > 0 ? span : size > 0 ? size : 1
        return reach / (Double(chart.ticks?.y ?? 4) * 10)
    }

    private var xStep: Double {
        let ticks = Set(xTicks).sorted()
        let gap = zip(ticks, ticks.dropFirst()).map { $1 - $0 }.filter { $0.isFinite && $0 > 0 }.min()
        return gap ?? max(abs(ticks.first ?? 1), 1)
    }

    private var stacking: MarkStackingMethod {
        switch chart.stack {
        case "grouped": .unstacked
        case "normalized": .normalized
        default: .standard
        }
    }

    private var crossesZero: Bool {
        guard chart.stack != "normalized", let low = ys.min(), let high = ys.max() else { return false }
        return chart.mark == "bar" || (low < 0 && high > 0)
    }

    private var xExtent: ClosedRange<Double> {
        let marked = (chart.references ?? []).flatMap { reference in
            [reference.x?.numeric, reference.at?.x.numeric] + (reference.span ?? []).map(\.numeric)
        }
        return FaceChartScale.extent(xs + marked.compactMap { $0 }, padded: chart.mark == "bar")
    }

    private var xCount: Int {
        let roomy = width > 0 ? max(2, Int(width / Self.tickRoom)) : 12
        return min(chart.ticks?.x ?? 5, roomy)
    }

    private var xTicks: [Double] { written?.ticks(within: width) ?? FaceChartScale.ticks(xs, wanted: xCount) }

    private func place(_ x: Double) -> String { written?.place(x) ?? PartFace.amount(x) }

    private var pointedNowhere: String? {
        if let x = pointedX, numeric, !chart.series.contains(where: { $0.points.contains { $0.x.numeric == x && $0.y.isFinite } }) {
            return place(x)
        }
        if let x = pointedLabel, !numeric, !chart.series.contains(where: { $0.points.contains { $0.x.words == x && $0.y.isFinite } }) {
            return x
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
            Group {
                if !drawable && !referenced { ink.nothing("Nothing to draw yet", style) }
                else if chart.mark == "sector" { sectorBlock }
                else if cells { FaceCellGrid(chart: chart, names: abouts, legend: chart.legend ?? true, near: $near) }
                else if multiples { FaceChartMultiples(chart: chart, names: abouts, colours: colours, pointedX: pointedXBinding, pointedLabel: pointedLabelBinding,
                                                       near: $near) }
                else { axes.frame(height: tall) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(FaceChartPointing(link: chart.link, names: abouts, x: own, near: near))
            if keyed, drawable {
                FaceChartKey(labels: names, colours: colours, swatch: swatch, down: false).padding(.top, NativeAgentSpacing.xs)
            }
            FaceStaleNote(stale: chart.stale)
        }
        .frame(maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .padding(style.insets)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(chartHand?.hand.holding == true ? nil : Animation.respecting(NativeAgentMotion.glideCurve, reduceMotion: reduceMotion), value: chart)
    }

    private var axes: some View {
        let ink = self.ink, xStep = numeric ? self.xStep : 1, yStep = self.yStep, empty = !drawable
        let naming = named && pointedX == nil && pointedLabel == nil, pointed = pointedX != nil || pointedLabel != nil
        return drawn
            .chartXAxis {
                if numeric {
                    AxisMarks(position: .bottom, values: xTicks) { value in
                        AxisTick(length: Self.tickLength, stroke: StrokeStyle(lineWidth: FaceInk.hairline)).foregroundStyle(ink.rule)
                        AxisValueLabel(anchor: value.index == value.count - 1 ? .topTrailing : written != nil && value.index == 0 ? .topLeading : nil,
                                       collisionResolution: .disabled, verticalSpacing: NativeAgentSpacing.xs) {
                            Text(value.as(Double.self).map { written?.place($0) ?? Self.tick($0, step: xStep) } ?? "").font(small.monospacedDigit())
                                .foregroundStyle(ink.quiet)
                        }
                    }
                } else {
                    AxisMarks(position: .bottom, values: .automatic(desiredCount: chart.ticks?.x == nil && width >= Self.tickRoom * 6 ? nil : xCount)) { _ in
                        AxisTick(length: Self.tickLength, stroke: StrokeStyle(lineWidth: FaceInk.hairline)).foregroundStyle(ink.rule)
                        AxisValueLabel(verticalSpacing: NativeAgentSpacing.xs).font(small.monospacedDigit()).foregroundStyle(ink.quiet)
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: chart.ticks?.y ?? 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: FaceInk.hairline)).foregroundStyle(gridded ? ink.grid : .clear)
                    AxisValueLabel(horizontalSpacing: NativeAgentSpacing.xs) {
                        Text(value.as(Double.self).map { written?.tick($0, step: yStep) ?? Self.tick($0, step: yStep) } ?? "").font(small.monospacedDigit())
                            .foregroundStyle(ink.quiet)
                    }
                }
            }
            .chartXAxisLabel(position: .bottom, alignment: .trailing, spacing: NativeAgentSpacing.xs) { axisName(chart.x) }
            .chartYAxisLabel(position: .top, alignment: .trailing, spacing: NativeAgentSpacing.xs) { axisName(chart.y) }
            .chartBackground { proxy in
                GeometryReader { geometry in
                    if let frame = proxy.plotFrame {
                        FaceChartBands(runs: bands(proxy, origin: geometry[frame].origin), plot: geometry[frame])
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let frame = proxy.plotFrame {
                        let plot = geometry[frame]
                        let _ = self.plot.keep(proxy, plot)
                        FaceChartNotes(proxy: proxy, notes: notes(proxy, origin: plot.origin), plot: plot, yielding: pointed)
                        if let nowhere = pointedNowhere {
                            Text("No reading at " + (written == nil ? xName + " " : "") + nowhere).font(small.weight(.medium)).foregroundStyle(ink.quiet)
                                .lineLimit(1)
                                .padding(.horizontal, NativeAgentSpacing.xs).padding(.vertical, 1)
                                .background(ink.plate, in: RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous))
                                .frame(width: plot.width, alignment: .topLeading)
                                .position(x: plot.midX, y: plot.minY + NativeAgentSpacing.sm)
                                .allowsHitTesting(false)
                        }
                        if empty {
                            ink.nothing("Nothing to draw yet", style)
                                .padding(.horizontal, NativeAgentSpacing.xs)
                                .background(ink.plate, in: RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous))
                                .position(x: plot.midX, y: plot.midY)
                                .allowsHitTesting(false)
                        } else if naming {
                            FaceChartEnds(ends: ends(proxy, origin: plot.origin), expected: names.count, plot: plot, collide: $collide)
                        }
                    }
                }
            }
            .modifier(FaceChartSense(link: chart.link, near: $near) { plot.spot(under: $0, of: chart, abouts, layout) })
    }

    private func notes(_ proxy: ChartProxy, origin: CGPoint) -> [FaceChartNotes.Note] {
        let given: [PartFace.Chart.Reference] = parted ? [] : chart.references ?? [], shade = self.shade
        return numeric ? FaceChartNotes.notes(given, x: { $0.numeric }, proxy: proxy, origin: origin, ink: ink, clear: { shade.clear($0) })
            : FaceChartNotes.notes(given, x: { Optional($0.words) }, proxy: proxy, origin: origin, ink: ink, clear: { shade.clear($0) })
    }

    private func ends(_ proxy: ChartProxy, origin: CGPoint) -> [FaceChartEnds.End] {
        let colours = self.colours
        func end<X: Plottable>(_ plot: Plot<X>) -> FaceChartEnds.End? {
            guard let x = proxy.position(forX: plot.x), let y = proxy.position(forY: plot.y) else { return nil }
            return FaceChartEnds.End(name: plot.series, index: plot.index, colour: plot.index < colours.count ? colours[plot.index] : ink.lead,
                                     at: CGPoint(x: origin.x + x, y: origin.y + y))
        }
        if numeric {
            let numbers: [Plot<Double>] = plots { $0.numeric.flatMap { $0.isFinite ? $0 : nil } }
            return numbers.filter(\.last).compactMap { end($0) }
        }
        let labels: [Plot<String>] = plots { Optional($0.words) }
        return labels.filter(\.last).compactMap { end($0) }
    }

    private func bands(_ proxy: ChartProxy, origin: CGPoint) -> [FaceChartBands.Run] {
        guard Self.banding(chart), chart.series.contains(where: { $0.points.contains { $0.low != nil && $0.high != nil } }) else { return [] }
        if numeric {
            let numbers: [Plot<Double>] = plots { $0.numeric.flatMap { $0.isFinite ? $0 : nil } }
            return FaceChartBands.runs(numbers.map { (series: $0.index, x: $0.x, low: $0.low, high: $0.high) }, colours: colours, fallback: ink.lead, proxy: proxy, origin: origin)
        }
        let labels: [Plot<String>] = plots { Optional($0.words) }
        return FaceChartBands.runs(labels.map { (series: $0.index, x: $0.x, low: $0.low, high: $0.high) }, colours: colours, fallback: ink.lead, proxy: proxy, origin: origin)
    }

    static func banding(_ chart: PartFace.Chart) -> Bool {
        PartFace.Chart.banded.contains(chart.mark) && (chart.mark != "area" || chart.series.count == 1 || chart.stack == "grouped")
    }

    static func tick(_ number: Double, step: Double, short: Bool = true) -> String {
        guard number.isFinite else { return "" }
        let fine = step.isFinite && step > 0 ? step : max(abs(number), 1)
        let finest = Int(log10(fine).rounded(.down)) - 1
        if short, abs(number) >= 10_000 {
            let digits = Int(log10(abs(number)).rounded(.down)) - finest + 1
            if digits <= 4 {
                return number.formatted(.number.notation(.compactName).precision(.significantDigits(1...max(2, digits))))
            }
        }
        return number.formatted(.number.grouping(.never).precision(.fractionLength(0...max(0, min(12, -finest)))))
    }

    private static func percent(_ share: Double) -> String {
        let percent = share * 100
        guard percent.isFinite else { return "" }
        if percent > 0 && percent < 0.1 { return "<0.1%" }
        return percent.formatted(.number.precision(.fractionLength(percent < 10 ? 0...1 : 0...0))) + "%"
    }

    @ViewBuilder private func axisName(_ name: String?) -> some View {
        if let name { Text(name).font(small.weight(.medium)).foregroundStyle(ink.quiet).lineLimit(1) }
    }

    private var narrow: Bool { width > 0 && width < Self.sideKey }

    @ViewBuilder private var sectorBlock: some View {
        let all: [Plot<String>] = plots { Optional($0.words) }.filter { $0.y >= 0 }
        let parts = all.filter { $0.y > 0 }
        let scale = parts.reduce(0) { max($0, $1.y) }
        let whole = parts.reduce(0) { $0 + $1.y / scale }
        let labels = Self.distinct(all.map(\.x))
        let sums = parts.reduce(into: [String: Double]()) { $0[$1.x, default: 0] += $1.y / scale }
        let shares = labels.map { Self.percent((sums[$0] ?? 0) / whole) }
        let spoken: [String?] = labels.indices.map { sums[labels[$0]] == nil ? PartFace.amount(0) + ", " + shares[$0] : nil }
        let key = FaceChartKey(labels: labels, colours: ink.series(labels.count), swatch: .dot, shares: shares, spoken: spoken, down: !narrow)
        let ring = sector(parts, scale: scale, whole: whole, key: key)
        if narrow {
            VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                ring.frame(height: min(Self.height, max(120, width * 0.8)))
                if chart.legend ?? true { key }
            }
        } else { ring.frame(height: Self.height) }
    }

    private func sector(_ parts: [Plot<String>], scale: Double, whole: Double, key: FaceChartKey) -> some View {
        let total = parts.reduce(0) { $0 + $1.y }
        let ink = self.ink, narrow = self.narrow, abouts = self.abouts, shade = self.shade
        return Chart(parts) { part in
            SectorMark(angle: .value(yName, part.y), innerRadius: .ratio(Self.hole), angularInset: 1.5)
                .cornerRadius(FaceInk.corner)
                .foregroundStyle(by: .value(xName, part.x))
                .accessibilityLabel(part.x)
                .opacity(shade.clear(part.series, words: part.x))
                .accessibilityValue(PartFace.amount(part.y) + ", " + Self.percent(part.y / scale / whole))
        }
        .chartForegroundStyleScale(domain: key.labels, range: key.colours)
        .chartLegend(position: .trailing, alignment: .center, spacing: NativeAgentSpacing.lg) {
            if chart.legend ?? true, !narrow { key }
        }
        .chartLegend(narrow || chart.legend == false ? .hidden : .automatic)
        .chartBackground { proxy in
            GeometryReader { geometry in
                if let frame = proxy.plotFrame {
                    let plot = geometry[frame]
                    let room = min(plot.width, plot.height) * 0.56, across = hypot(centre.width, centre.height)
                    VStack(spacing: 0) {
                        if total.isFinite {
                            Text(total.formatted(.number.grouping(.never).precision(.significantDigits(1...15))))
                                .font(style.figure.monospacedDigit())
                                .contentTransition(.numericText(value: total))
                        }
                        if let y = chart.y { Text(y).font(small).foregroundStyle(ink.quiet) }
                    }
                    .lineLimit(1)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { centre = $0 }
                    .scaleEffect(across > room && room > 0 ? room / across : 1)
                    .position(x: plot.midX, y: plot.midY)
                    let _ = self.plot.keep(proxy, plot)
                }
            }
        }
        .modifier(FaceChartSense(link: chart.link, near: $near) { point in
            let from = CGPoint(x: point.x - plot.frame.midX, y: point.y - plot.frame.midY)
            let radius = min(plot.frame.width, plot.frame.height) / 2, away = hypot(from.x, from.y)
            guard total > 0, away <= radius, away >= radius * Self.hole else { return nil }
            var left = (atan2(from.x, -from.y) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1) * total
            for part in parts {
                left -= part.y
                guard left <= 0 else { continue }
                guard let x = abouts.worded[part.x] else { return nil }
                return abouts.spot(part.index, at: x, y: part.y)
            }
            return nil
        })
    }

    @ViewBuilder private var drawn: some View {
        if chart.mark == "point" && !single {
            plotted.chartForegroundStyleScale(domain: names, range: colours)
                .chartSymbolScale(domain: names, range: Array(Self.symbols.prefix(max(1, names.count))))
                .chartLegend(.hidden)
        } else {
            plotted.chartForegroundStyleScale(domain: names, range: colours).chartLegend(.hidden)
        }
    }

    @ViewBuilder private var plotted: some View {
        if numeric {
            let numbers: [Plot<Double>] = ordered(plots { $0.numeric.flatMap { $0.isFinite ? $0 : nil } })
            let placed: [Placed<Double>] = references { $0.numeric }, shade = self.shade
            Chart {
                ForEach(placed.filter { $0.reference.span != nil }) { reference($0).opacity(shade.clear($0.reference)) }
                if crossesZero { zeroLine }
                ForEach(numbers) { mark($0).opacity(shade.clear($0.series, $0.x)) }
                if stackedBars || stackedAreas { ForEach(edges(numbers)) { seam($0) } }
                ForEach(numbers.filter(\.last)) { end($0, alone: numbers.count == 1).opacity(shade.clear($0.series, $0.x)) }
                ForEach(placed.filter { $0.reference.span == nil }) { reference($0).opacity(shade.clear($0.reference)) }
                if let x = pointedX, pointedNowhere == nil {
                    crosshair(x, words: place(x), points: numbers.filter { $0.x == x }) { $0.numeric == x }
                }
            }
            .chartXScale(domain: xExtent)
            .chartXSelection(value: pointedXBinding)
        } else {
            let labels: [Plot<String>] = ordered(plots { Optional($0.words) })
            let placed: [Placed<String>] = references { Optional($0.words) }, shade = self.shade
            let drawn = Chart {
                ForEach(placed.filter { $0.reference.span != nil }) { reference($0).opacity(shade.clear($0.reference)) }
                if crossesZero { zeroLine }
                ForEach(labels) { mark($0).opacity(shade.clear($0.series, words: $0.x)) }
                if stackedBars || stackedAreas { ForEach(edges(labels)) { seam($0) } }
                ForEach(labels.filter(\.last)) { end($0, alone: labels.count == 1).opacity(shade.clear($0.series, words: $0.x)) }
                ForEach(placed.filter { $0.reference.span == nil }) { reference($0).opacity(shade.clear($0.reference)) }
                if let x = pointedLabel, pointedNowhere == nil {
                    crosshair(x, words: x, points: labels.filter { $0.x == x }) { $0.words == x }
                }
            }
            .chartXSelection(value: pointedLabelBinding)
            if let order = written?.order { drawn.chartXScale(domain: order) } else { drawn }
        }
    }

    private var zeroLine: some ChartContent {
        RuleMark(y: .value(yName, 0)).foregroundStyle(ink.rule).lineStyle(StrokeStyle(lineWidth: FaceInk.rule))
    }

    @ChartContentBuilder private func crosshair<X: Plottable>(_ x: X, words: String, points: [Plot<X>],
                                                              at: (PartFace.Chart.X) -> Bool) -> some ChartContent {
        let values = chart.series.enumerated().map { place, series in
            (chart.series.count > 1 ? series.name + " " : "") + (series.points.first { at($0.x) && $0.y.isFinite }.map { point in
                amount(point, of: place)
                    + (point.low.flatMap { low in point.high.map { " (" + PartFace.amount(low) + "\u{2013}" + PartFace.amount($0) + ")" } } ?? "")
            } ?? "no reading here")
        }
        RuleMark(x: .value(xName, x)).foregroundStyle(ink.rule).lineStyle(StrokeStyle(lineWidth: FaceInk.rule))
            .annotation(position: .overlay, alignment: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(words).foregroundStyle(ink.quiet)
                    Text(values.joined(separator: "\n")).monospacedDigit()
                }
                .font(small.weight(.medium))
                .padding(NativeAgentSpacing.xs)
                .background(ink.plate, in: RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous))
            }
        if unstacked {
            ForEach(points) { point in
                PointMark(x: .value(xName, point.x), y: .value(yName, point.y))
                    .symbolSize(30)
                    .foregroundStyle(by: .value("Series", point.series))
            }
        }
    }

    private func amount(_ point: PartFace.Chart.Point, of series: Int) -> String {
        written?.cells[series][point.x] ?? PartFace.amount(point.y)
    }

    private func plots<X: Plottable>(_ pick: (PartFace.Chart.X) -> X?) -> [Plot<X>] {
        var plots: [Plot<X>] = []
        for (place, series) in chart.series.enumerated() {
            let index = names.firstIndex(of: series.name) ?? 0
            let start = plots.count
            var run = 0
            for point in series.points {
                guard point.y.isFinite else {
                    if written != nil { run += 1 }
                    continue
                }
                guard let x = pick(point.x) else { continue }
                let banded = point.low.flatMap { low in point.high.map { low.isFinite && $0.isFinite && low <= $0 } } == true
                plots.append(Plot(id: plots.count, series: series.name, index: index, x: x, y: point.y,
                                  low: banded ? point.low : nil, high: banded ? point.high : nil,
                                  words: amount(point, of: place), run: run))
            }
            guard plots.count > start else { continue }
            let tail = numeric
                ? (start..<plots.count).max { (plots[$0].x as? Double ?? 0) < (plots[$1].x as? Double ?? 0) } ?? plots.count - 1
                : plots.count - 1
            plots[tail].last = true
            guard run > 0 else { continue }
            for place in start..<plots.count {
                plots[place].alone = (place == start || plots[place - 1].run != plots[place].run)
                    && (place == plots.count - 1 || plots[place + 1].run != plots[place].run)
            }
        }
        return plots
    }

    private func ordered<X: Plottable>(_ plots: [Plot<X>]) -> [Plot<X>] {
        guard let highlight, unstacked else { return plots }
        return plots.filter { $0.series != highlight } + plots.filter { $0.series == highlight }
    }

    private func references<X: Plottable>(_ pick: (PartFace.Chart.X) -> X?) -> [Placed<X>] {
        var placed: [Placed<X>] = []
        for (index, reference) in (parted ? [] : chart.references ?? []).enumerated() {
            if [reference.y, reference.from, reference.to, reference.at?.y].contains(where: { $0.map { !$0.isFinite } ?? false }) { continue }
            if let at = reference.at {
                if let x = pick(at.x) { placed.append(Placed(id: index, reference: reference, x: x, to: nil)) }
            } else if let span = reference.span {
                if span.count == 2, let from = pick(span[0]), let to = pick(span[1]) {
                    placed.append(Placed(id: index, reference: reference, x: from, to: to))
                }
            } else if reference.y != nil || (reference.from != nil && reference.to != nil) {
                placed.append(Placed(id: index, reference: reference, x: nil, to: nil))
            } else if let x = reference.x.flatMap(pick) {
                placed.append(Placed(id: index, reference: reference, x: x, to: nil))
            }
        }
        return placed
    }

    private var unstacked: Bool {
        chart.mark == "point" || (lined && (chart.mark != "area" || single || chart.stack == "grouped"))
    }

    private var lone: Bool { chart.series.allSatisfy { $0.points.filter(\.y.isFinite).count <= 1 } }

    private func stroke<X: Plottable>(_ plot: Plot<X>) -> StrokeStyle {
        let muted = highlight.map { $0 != plot.series } ?? false
        return StrokeStyle(lineWidth: muted ? FaceInk.fine : FaceInk.stroke, lineCap: .round, lineJoin: .round, dash: Self.dash(plot.index))
    }

    @ChartContentBuilder private func mark<X: Plottable>(_ plot: Plot<X>) -> some ChartContent {
        let x = PlottableValue<X>.value(xName, plot.x), y = PlottableValue<Double>.value(yName, plot.y)
        let series = PlottableValue<String>.value("Series", plot.series)
        let line = stroke(plot)
        if chart.mark == "bar" {
            if chart.stack == "grouped" {
                BarMark(x: x, y: y).cornerRadius(FaceInk.corner).foregroundStyle(by: series).position(by: series)
                    .accessibilityLabel(plot.series).accessibilityValue(said(plot))
            } else {
                BarMark(x: x, y: y, width: single ? .automatic : Self.barWidth, stacking: stacking)
                    .cornerRadius(single ? FaceInk.corner : 1).foregroundStyle(by: series)
                    .accessibilityLabel(plot.series).accessibilityValue(said(plot))
            }
        } else if chart.mark == "area" {
            if single {
                AreaMark(x: x, y: y).interpolationMethod(.monotone)
                    .foregroundStyle(LinearGradient(colors: [colours[0].opacity(0.3), colours[0].opacity(0)], startPoint: .top, endPoint: .bottom))
                    .accessibilityHidden(true)
                LineMark(x: x, y: y).interpolationMethod(.monotone).lineStyle(line).foregroundStyle(by: series)
                    .accessibilityLabel(plot.series).accessibilityValue(said(plot))
            } else if chart.stack == "grouped" {
                AreaMark(x: x, y: y, stacking: .unstacked).interpolationMethod(.monotone).foregroundStyle(by: series).opacity(0.22)
                    .accessibilityHidden(true)
                LineMark(x: x, y: y).interpolationMethod(.monotone).lineStyle(line).foregroundStyle(by: series)
                    .accessibilityLabel(plot.series).accessibilityValue(said(plot))
            } else {
                AreaMark(x: x, y: y, stacking: stacking).interpolationMethod(.monotone).foregroundStyle(by: series).opacity(0.62)
                    .accessibilityLabel(plot.series).accessibilityValue(said(plot))
            }
        } else if chart.mark == "point" {
            PointMark(x: x, y: y).symbolSize(36).foregroundStyle(by: series).symbol(by: series)
                .accessibilityLabel(plot.series).accessibilityValue(said(plot))
        } else {
            LineMark(x: x, y: y, series: .value("Run", "\(plot.index).\(plot.run)")).interpolationMethod(.monotone).lineStyle(line)
                .foregroundStyle(by: series)
                .accessibilityLabel(plot.series).accessibilityValue(said(plot))
            if plot.alone { PointMark(x: x, y: y).symbolSize(24).foregroundStyle(by: series).accessibilityHidden(true) }
        }
    }

    @ChartContentBuilder private func end<X: Plottable>(_ plot: Plot<X>, alone: Bool) -> some ChartContent {
        if lined, unstacked {
            let marked = PointMark(x: .value(xName, plot.x), y: .value(yName, plot.y))
                .symbolSize(alone || lone ? 36 : 24)
                .foregroundStyle(by: .value("Series", plot.series))
                .accessibilityHidden(true)
            if single {
                marked.annotation(position: .top, alignment: .trailing, spacing: NativeAgentSpacing.xs,
                                  overflowResolution: .init(x: .fit(to: .plot), y: .fit(to: .plot))) {
                    Text(plot.words).font(small.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary).lineLimit(1)
                        .padding(.horizontal, NativeAgentSpacing.xs).padding(.vertical, 1)
                        .background(ink.plate, in: RoundedRectangle(cornerRadius: FaceInk.chip, style: .continuous))
                        .opacity(pointedX == nil && pointedLabel == nil ? 1 : 0)
                }
            } else {
                marked
            }
        }
    }

    private func edges<X: Plottable & Hashable>(_ plots: [Plot<X>]) -> [Edge<X>] {
        let scale = plots.reduce(0) { max($0, abs($1.y)) }
        guard scale > 0, scale.isFinite else { return [] }
        var up: [X: Double] = [:], down: [X: Double] = [:], outer: [X: [Bool: Int]] = [:]
        var raw: [(plot: Plot<X>, sum: Double)] = []
        for plot in plots {
            let rising = plot.y >= 0, part = plot.y / scale
            let sum = (rising ? up[plot.x, default: 0] : down[plot.x, default: 0]) + part
            if rising { up[plot.x] = sum } else { down[plot.x] = sum }
            outer[plot.x, default: [:]][rising] = raw.count
            raw.append((plot, sum))
        }
        return raw.enumerated().compactMap { index, entry in
            let plot = entry.plot, rising = plot.y >= 0
            let whole = rising ? up[plot.x] ?? 0 : abs(down[plot.x] ?? 0)
            let top = chart.stack == "normalized" ? (whole > 0 ? entry.sum / whole : 0) : entry.sum * scale
            guard top.isFinite else { return nil }
            return Edge(id: plot.id, series: plot.series, index: plot.index, x: plot.x, top: top, outer: outer[plot.x]?[rising] == index)
        }
    }

    @ChartContentBuilder private func seam<X: Plottable>(_ edge: Edge<X>) -> some ChartContent {
        if stackedAreas {
            LineMark(x: .value(xName, edge.x), y: .value(yName, edge.top), series: .value("Series", edge.series))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: (highlight.map { $0 != edge.series } ?? false) ? FaceInk.fine : FaceInk.stroke, lineCap: .round,
                                       lineJoin: .round, dash: Self.dash(edge.index)))
                .foregroundStyle(by: .value("Series", edge.series))
                .accessibilityHidden(true)
        } else if !edge.outer {
            RectangleMark(x: .value(xName, edge.x), y: .value(yName, edge.top), width: Self.barWidth, height: .fixed(Self.seamHeight))
                .foregroundStyle(ink.plate)
                .accessibilityHidden(true)
        }
    }

    private func said<X: Plottable>(_ plot: Plot<X>) -> String {
        let shown: String = (plot.x as? Double).map(place) ?? (plot.x as? String) ?? ""
        if written != nil { return shown + ", " + plot.words }
        let band = plot.low.flatMap { low in plot.high.map { ", from " + PartFace.amount(low) + " to " + PartFace.amount($0) } } ?? ""
        return xName + " " + shown + ", " + yName + " " + PartFace.amount(plot.y) + band
    }

    @ChartContentBuilder private func reference<X: Plottable>(_ placed: Placed<X>) -> some ChartContent {
        let reference = placed.reference
        let tint = referenceInk(reference.tone)
        let rule = StrokeStyle(lineWidth: FaceInk.rule, dash: [4, 3])
        if let at = reference.at, let x = placed.x {
            let dot = reference.tone == nil ? ink.lead : tint
            PointMark(x: .value(xName, x), y: .value(yName, at.y)).symbolSize(44).foregroundStyle(dot)
                .accessibilityLabel(reference.label ?? "Note")
                .accessibilityValue(xName + " " + at.x.words + ", " + yName + " " + PartFace.amount(at.y))
        } else if let x = placed.x, let to = placed.to {
            RectangleMark(xStart: .value(xName, x), xEnd: .value(xName, to)).foregroundStyle(tint.opacity(0.1))
        } else if let y = reference.y {
            RuleMark(y: .value(yName, y)).foregroundStyle(tint).lineStyle(rule)
        } else if let from = reference.from, let to = reference.to {
            RectangleMark(yStart: .value(yName, from), yEnd: .value(yName, to)).foregroundStyle(tint.opacity(0.1))
        } else if let x = placed.x {
            RuleMark(x: .value(xName, x)).foregroundStyle(tint).lineStyle(rule)
        } else {
            RuleMark(y: .value(yName, 0)).foregroundStyle(Color.clear)
        }
    }

    private func referenceInk(_ tone: String?) -> Color {
        tone == "accent" ? ink.lead : ink.status(tone) ?? ink.rule
    }

    static func dash(_ index: Int) -> [CGFloat] { dashes[index % dashes.count] }

    private static func known(_ mark: String) -> Bool { PartFace.Chart.marks.contains(mark) }

    static func distinct(_ words: [String]) -> [String] {
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
    }
}
