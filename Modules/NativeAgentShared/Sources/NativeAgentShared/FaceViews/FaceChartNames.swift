import Foundation
import SwiftUI
// Blueprint: | `FaceChartNames.swift` | A chart's names indexed once for each version of it (`FaceChartIndex`): every name it has, the x a named point stands at, the x its words say and what each series is about there; and `FaceChartShade`, how far each mark recedes while one of those names is pointed at, worked out once a drawing |

struct FaceChartNames {
    typealias X = PartFace.Chart.X

    private enum About { case whole(String), points([X: String]) }

    let chart: PartFace.Chart
    let written: FaceChartWords?
    let drawing: String?
    let at: String?
    let all: [String]
    private(set) var places: [String: X] = [:]
    private(set) var worded: [String: X] = [:]
    private let held: Set<String>
    private var series: [About?] = []
    private var wholes: [String: Set<String>] = [:]
    private var points: [String: [String: X]] = [:]

    init(_ chart: PartFace.Chart, written: FaceChartWords?, drawing: String?) {
        self.chart = chart
        self.written = written
        self.drawing = drawing
        at = drawing.map { _ in Date.now.ISO8601Format() }
        all = chart.abouts
        held = Set(all)
        for given in chart.series {
            for point in given.points where worded[point.x.words] == nil { worded[point.x.words] = point.x }
            switch given.about {
            case .whole(let name)?:
                wholes[given.name, default: []].insert(name)
                series.append(.whole(name))
            case .points(let named)?:
                let drawn = Set(given.points.map(\.x))
                var at: [X: String] = [:]
                for (name, x) in named.sorted(by: { $0.key < $1.key }) where drawn.contains(x) {
                    if at[x] == nil { at[x] = name }
                    if places[name] == nil { places[name] = x }
                    points[given.name, default: [:]][name] = x
                }
                series.append(.points(at))
            case nil: series.append(nil)
            }
        }
    }

    func has(_ name: String) -> Bool { held.contains(name) }

    func name(of index: Int, at x: X) -> String? {
        guard series.indices.contains(index) else { return nil }
        return switch series[index] {
        case .whole(let name)?: name
        case .points(let named)?: named[x]
        case nil: nil
        }
    }

    func only(at x: X) -> String? {
        let names = Set(series.indices.compactMap { index -> String? in
            guard case .points(let named)? = series[index] else { return nil }
            return named[x]
        })
        return names.count == 1 ? names.first : nil
    }

    func brings(_ name: String, series given: String, x: X?, each: Bool) -> Bool {
        if wholes[given]?.contains(name) == true { return true }
        guard let place = points[given]?[name] else { return false }
        return !each || place == x
    }
}

@MainActor final class FaceChartIndex {
    private var held: FaceChartNames?

    func names(of chart: PartFace.Chart, written: FaceChartWords?, drawing: String?) -> FaceChartNames {
        if let held, held.chart == chart, held.written == written, held.drawing == drawing { return held }
        let names = FaceChartNames(chart, written: written, drawing: drawing)
        held = names
        return names
    }
}

struct FaceChartShade {
    let names: FaceChartNames
    let brought: String?
    let each: Bool
    let faded: Double

    init(_ names: FaceChartNames, pointed: String?, each: Bool, raised: Bool) {
        self.names = names
        brought = pointed.flatMap { names.has($0) ? $0 : nil }
        self.each = each
        faded = raised ? FaceAttention.recedesClearly : FaceAttention.recedes
    }

    func clear(_ series: String, _ x: PartFace.Chart.X?) -> Double {
        guard let brought else { return 1 }
        return names.brings(brought, series: series, x: x, each: each) ? 1 : faded
    }

    func clear(_ series: String, _ x: Double) -> Double { brought == nil ? 1 : clear(series, PartFace.Chart.X.number(x)) }
    func clear(_ series: String, words: String) -> Double { brought == nil ? 1 : clear(series, names.worded[words]) }
    func clear(_ reference: PartFace.Chart.Reference) -> Double { brought == nil || reference.about == brought ? 1 : faded }
}
