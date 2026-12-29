import Charts
import Foundation
import SwiftUI
// Blueprint: | `FaceChartView+Plots.swift` | Projects series and references onto the chart's x axis, keeping runs, bands and endpoints |

extension FaceChartView {
    struct Plot<X: Plottable>: Identifiable {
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

    enum Projection {
        case numbers([Plot<Double>])
        case labels([Plot<String>])
    }

    struct Placed<X: Plottable>: Identifiable {
        let id: Int
        let reference: PartFace.Chart.Reference
        let x: X?
        let to: X?
    }

    func amount(_ point: PartFace.Chart.Point, of series: Int) -> String {
        written?.cells[series][point.x] ?? PartFace.amount(point.y)
    }

    func plots<X: Plottable>(_ pick: (PartFace.Chart.X) -> X?) -> [Plot<X>] {
        let indices = Dictionary(uniqueKeysWithValues: zip(names, names.indices))
        var plots: [Plot<X>] = []
        for (place, series) in chart.series.enumerated() {
            let index = indices[series.name] ?? 0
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

    func references<X: Plottable>(_ pick: (PartFace.Chart.X) -> X?) -> [Placed<X>] {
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
}
