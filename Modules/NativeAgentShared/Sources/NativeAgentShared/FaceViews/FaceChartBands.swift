import Charts
import SwiftUI
// Blueprint: | `FaceChartBands.swift` | A chart's uncertainty bands, drawn behind its marks inside the plot: each series' points that carry a band, in their given order, joined into runs that break wherever a point carries none, so a band never bridges a stretch with no declared low and high; a run of two or more points a faint wash of its series' ink between its highs and lows, a lone banded point a whisker from its low to its high with short caps in that ink; positions read from the chart's own scales, held inside the plot, hidden from assistive tools since each mark speaks its own band |

struct FaceChartBands: View {
    struct Spot {
        let x: CGFloat
        let low: CGFloat
        let high: CGFloat
    }

    struct Run {
        let colour: Color
        let spots: [Spot]
    }

    static let wash = 0.18
    static let cap: CGFloat = 6

    let runs: [Run]
    let plot: CGRect

    var body: some View {
        Canvas { context, _ in
            context.clip(to: Path(plot))
            for run in runs {
                if run.spots.count == 1, let spot = run.spots.first {
                    var whisker = Path()
                    whisker.move(to: CGPoint(x: spot.x, y: spot.low))
                    whisker.addLine(to: CGPoint(x: spot.x, y: spot.high))
                    for end in [spot.low, spot.high] {
                        whisker.move(to: CGPoint(x: spot.x - Self.cap / 2, y: end))
                        whisker.addLine(to: CGPoint(x: spot.x + Self.cap / 2, y: end))
                    }
                    context.stroke(whisker, with: .color(run.colour), lineWidth: FaceInk.rule)
                } else if let first = run.spots.first {
                    var wash = Path()
                    wash.move(to: CGPoint(x: first.x, y: first.high))
                    for spot in run.spots.dropFirst() { wash.addLine(to: CGPoint(x: spot.x, y: spot.high)) }
                    for spot in run.spots.reversed() { wash.addLine(to: CGPoint(x: spot.x, y: spot.low)) }
                    wash.closeSubpath()
                    context.fill(wash, with: .color(run.colour.opacity(Self.wash)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func runs<X: Plottable>(_ points: [(series: Int, x: X, low: Double?, high: Double?)], colours: [Color], fallback: Color,
                                   proxy: ChartProxy, origin: CGPoint) -> [Run] {
        var runs: [Run] = []
        var spots: [Spot] = []
        var current: Int?
        func close() {
            if let current, !spots.isEmpty { runs.append(Run(colour: current < colours.count ? colours[current] : fallback, spots: spots)) }
            spots = []
        }
        for point in points {
            if point.series != current { close(); current = point.series }
            guard let low = point.low, let high = point.high, let x = proxy.position(forX: point.x),
                  let bottom = proxy.position(forY: low), let top = proxy.position(forY: high),
                  x.isFinite, bottom.isFinite, top.isFinite else {
                close()
                continue
            }
            spots.append(Spot(x: origin.x + x, low: origin.y + bottom, high: origin.y + top))
        }
        close()
        return runs
    }
}
