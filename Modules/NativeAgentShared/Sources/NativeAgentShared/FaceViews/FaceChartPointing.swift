import Charts
import SwiftUI
// Blueprint: | `FaceChartPointing.swift` | A chart in its face's one attention: `FaceChartPlot`, where a chart's own proxy last drew its plot and every point of its series in it, stacked and grouped as the marks are, and what is under a point there (`FaceChartSpot`: a reference's own mark, else the nearest point or line of the plotted series by both x and y, else the band it lies in); `FaceChartPointing`, the exact endpoint or reference, its written value, column and drawing under the pointer told to the attention with the chart's link, and a keyboard and VoiceOver stop per name or charted cell behind the chart; and `FaceChartSense`, that spot as the pointer moves, held with its link and x by a click or tap, a click on nothing letting go |

extension PartFace.Chart {
    var abouts: [String] {
        Set(series.flatMap(\.abouts) + (references ?? []).compactMap(\.about)).sorted()
    }
}

struct FaceChartSpot: Equatable {
    let name: String?
    var x: PartFace.Chart.X? = nil
    var point: InHand.Point?
}

extension FaceChartNames {
    func spot(_ index: Int, at x: X, y: Double) -> FaceChartSpot {
        let place = x.numeric.flatMap { written?.place($0) } ?? x.words
        let amount = written?.cells[index][x] ?? (PartFace.amount(y) + (chart.y.map { " " + $0 } ?? ""))
        let point = InHand.Point(series: chart.series[index].name, x: place, value: amount, column: written?.columns[index],
                                 drawing: drawing, at: at)
        return FaceChartSpot(name: name(of: index, at: x), x: x, point: point)
    }

    func spot(_ reference: PartFace.Chart.Reference) -> FaceChartSpot {
        let point = InHand.Point(series: reference.said, x: "", value: "", drawing: drawing, at: at)
        return FaceChartSpot(name: reference.about, x: reference.at?.x ?? reference.x, point: point)
    }
}

@MainActor final class FaceChartPlot {
    typealias X = PartFace.Chart.X

    enum Layout { case lines, points, grouped, stacked, normalized }

    private struct Drawn {
        let series: Int
        let x: X
        let y: Double
        let at: CGFloat
        let top: CGFloat
        let bottom: CGFloat
        let before: Int?

        func away(_ point: CGPoint) -> CGFloat { hypot(point.x - at, max(0, top - point.y, point.y - bottom)) }
    }

    private(set) var proxy: ChartProxy?
    private(set) var frame = CGRect.zero
    private var drawn: [Drawn]?

    func keep(_ proxy: ChartProxy, _ frame: CGRect) {
        self.proxy = proxy
        self.frame = frame
        drawn = nil
    }

    func spot(under point: CGPoint, of chart: PartFace.Chart, _ names: FaceChartNames, _ layout: Layout, series: Int? = nil) -> FaceChartSpot? {
        guard let proxy, frame.contains(point) else { return nil }
        let at = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY), reach = CGFloat(PartFace.Ask.reach) / 2, close = reach / 2
        let numeric = chart.numeric, references = chart.references ?? []
        func across(_ x: X?) -> CGFloat? { x.flatMap { Self.across($0, proxy, numeric) } }
        func up(_ y: Double?) -> CGFloat? { y.flatMap { proxy.position(forY: $0) } }
        for reference in references {
            if let place = reference.at {
                if let x = across(place.x), let y = up(place.y), hypot(x - at.x, y - at.y) <= reach { return names.spot(reference) }
            } else if reference.span == nil, reference.from == nil {
                if let y = up(reference.y), abs(y - at.y) <= close { return names.spot(reference) }
                if let x = across(reference.x), abs(x - at.x) <= close { return names.spot(reference) }
            }
        }
        let nearest = self.nearest(to: at, of: chart, layout, proxy, numeric, series)
        let named = nearest.map { near in
            near.tied ? FaceChartSpot(name: nil) : names.spot(near.drawn.series, at: near.drawn.x, y: near.drawn.y)
        }
        if let named, let nearest, nearest.away <= reach { return named }
        for reference in references {
            if let span = reference.span, span.count == 2, let from = across(span[0]), let to = across(span[1]),
               at.x >= min(from, to), at.x <= max(from, to) { return names.spot(reference) }
            if let from = up(reference.from), let to = up(reference.to), at.y >= min(from, to), at.y <= max(from, to) { return names.spot(reference) }
        }
        if layout == .lines || layout == .points, let nearest, abs(at.x - nearest.drawn.at) > reach { return nil }
        return named
    }

    private static func across(_ x: X, _ proxy: ChartProxy, _ numeric: Bool) -> CGFloat? {
        numeric ? x.numeric.flatMap { proxy.position(forX: $0) } : proxy.position(forX: x.words)
    }

    private func nearest(to at: CGPoint, of chart: PartFace.Chart, _ layout: Layout, _ proxy: ChartProxy,
                         _ numeric: Bool, _ series: Int?) -> (drawn: Drawn, away: CGFloat, tied: Bool)? {
        let all = drawn ?? Self.drawn(chart, layout, proxy, numeric)
        drawn = all
        var nearest: (drawn: Drawn, away: CGFloat, tied: Bool)?
        func near(_ drawn: Drawn, _ away: CGFloat) {
            if away < nearest?.away ?? .infinity { nearest = (drawn, away, false) }
            else if let hit = nearest, away == hit.away, hit.drawn.series != drawn.series || hit.drawn.x != drawn.x || hit.drawn.y != drawn.y {
                nearest?.tied = true
            }
        }
        for drawn in all where series == nil || drawn.series == series {
            guard let before = drawn.before else {
                near(drawn, drawn.away(at))
                continue
            }
            let from = all[before], along = drawn.at - from.at, down = drawn.top - from.top, length = along * along + down * down
            let part = length > 0 ? min(1, max(0, ((at.x - from.at) * along + (at.y - from.top) * down) / length)) : 1
            near(part < 0.5 ? from : drawn, hypot(at.x - from.at - along * part, at.y - from.top - down * part))
        }
        return nearest
    }

    private static func groupWidth(_ chart: PartFace.Chart, _ proxy: ChartProxy) -> CGFloat {
        let xs = Set(chart.series.flatMap { $0.points.compactMap(\.x.numeric) })
        let positions = xs.compactMap { proxy.position(forX: $0) }.sorted()
        return zip(positions, positions.dropFirst()).map { $1 - $0 }.filter { $0 > 0 }.min() ?? proxy.plotSize.width
    }

    private static func drawn(_ chart: PartFace.Chart, _ layout: Layout, _ proxy: ChartProxy, _ numeric: Bool) -> [Drawn] {
        var drawn: [Drawn] = []
        let numericBand: CGFloat? = if numeric && layout == .grouped {
            groupWidth(chart, proxy)
        } else { nil }
        var rises: [X: Double] = [:], falls: [X: Double] = [:], wholes: [X: (up: Double, down: Double)] = [:]
        if layout == .normalized {
            for point in chart.series.flatMap(\.points) where point.y.isFinite {
                let whole = wholes[point.x] ?? (up: 0, down: 0)
                wholes[point.x] = point.y >= 0 ? (up: whole.up + point.y, down: whole.down) : (up: whole.up, down: whole.down - point.y)
            }
        }
        for (index, series) in chart.series.enumerated() {
            var before: Int?
            for point in series.points {
                guard point.y.isFinite else {
                    before = nil
                    continue
                }
                guard var at = across(point.x, proxy, numeric) else { continue }
                var from = point.y, to = point.y
                switch layout {
                case .lines, .points: break
                case .grouped:
                    from = 0
                    let offset = (CGFloat(index) + 0.5) / CGFloat(chart.series.count) - 0.5
                    if let numericBand { at += numericBand * offset }
                    else if let band = proxy.positionRange(forX: point.x.words) { at += (band.upperBound - band.lowerBound) * offset }
                case .stacked, .normalized:
                    let up = point.y >= 0
                    let whole = layout == .normalized ? wholes[point.x].map { up ? $0.up : $0.down } ?? 0 : 1
                    from = (up ? rises : falls)[point.x] ?? 0
                    to = from + (whole > 0 ? point.y / whole : 0)
                    if up { rises[point.x] = to } else { falls[point.x] = to }
                }
                guard let start = proxy.position(forY: from), let end = proxy.position(forY: to) else { continue }
                drawn.append(Drawn(series: index, x: point.x, y: point.y, at: at, top: min(start, end), bottom: max(start, end), before: before))
                if layout == .lines { before = drawn.count - 1 }
            }
        }
        return drawn
    }
}

struct FaceChartPointing: ViewModifier {
    let link: String?
    let names: FaceChartNames
    let x: PartFace.Chart.X?
    let near: FaceChartSpot?
    @Environment(FaceAttention.self) private var attention: FaceAttention?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background {
                if names.written != nil {
                    ForEach(names.chart.series.indices, id: \.self) { index in
                        ForEach(names.chart.series[index].points, id: \.x) { sample in
                            if sample.y.isFinite, let name = names.name(of: index, at: sample.x) {
                                FaceNamedTarget(name: name, link: link, x: sample.x, point: names.spot(index, at: sample.x, y: sample.y).point)
                            }
                        }
                    }
                } else {
                    ForEach(names.all, id: \.self) { FaceNamedTarget(name: $0, link: link, x: names.places[$0]) }
                }
            }
            .onChange(of: x) { tell() }
            .onChange(of: near) { tell() }
            .onDisappear { attention?.point(nil, by: id) }
    }

    private func tell() {
        attention?.point(near?.name ?? x.flatMap(names.only(at:)), link: link, x: link == nil ? nil : x ?? near?.x, point: near?.point, by: id)
    }
}

struct FaceChartSense: ViewModifier {
    let link: String?
    @Binding var near: FaceChartSpot?
    let spot: (CGPoint) -> FaceChartSpot?
    @Environment(FaceAttention.self) private var attention: FaceAttention?

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                let now: FaceChartSpot? = if case .active(let point) = phase { spot(point) } else { nil }
                if now != near { near = now }
            }
            .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                guard let under = spot(tap.location), let point = under.point else {
                    attention?.letGo()
                    return
                }
                attention?.hold(under.name, link: link, x: under.x, point: point)
            }, isEnabled: attention != nil)
    }
}
