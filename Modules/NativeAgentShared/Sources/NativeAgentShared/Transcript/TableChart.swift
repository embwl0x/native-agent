import Foundation
// Blueprint: | `TableChart.swift` | A transcript table seen as a chart, or nil when it would make a poor one: decided once from the finished table's read columns. The first column of words or dates names the rows; a row whose name says it is a total or an average is left out when its amounts prove it, or when it says nothing else; moments make a line, a few short names standing bars, other names lying ones; amounts of one unit are series together at the size the greatest was written in, bare numbers only within tenfold of each other, and different units are measures apart; only a column read as amounts is drawn, and not one that never differs; a series is known by its column, and no two are shown by one name; names that repeat, more bars than can be told apart and too many series make none |

public struct TableChart: Equatable, Sendable {
    enum Form: Equatable, Sendable { case line, standing, lying }

    struct Series: Equatable, Sendable {
        let column: Int
        let name: String
        let values: [Int: Double]
    }

    struct Measure: Equatable, Sendable {
        let unit: TableUnit
        let series: [Series]
    }

    let form: Form
    var names: [Int: String] { labels.names }
    let labels: Labels
    let moments: [Int: Double]
    let measures: [Measure]

    private static let mostMeasures = 4
    private static let mostLines = 6
    private static let mostBarSeries = 4
    private static let mostNames = 24
    private static let mostBars = 48
    private static let mostMoments = 366
    private static let standingNames = 5
    private static let standingBars = 15
    private static let standingLength = 12
    private static let sums: Set<String> = ["total", "totals", "subtotal", "sum", "overall"]
    private static let means: Set<String> = ["average", "avg", "mean", "overall"]
    private static let joining: Set<String> = ["grand", "all", "of", "the", "and"]

    static func isSummaryLabel(_ text: String) -> Bool {
        text.contains(where: \.isLetter) && TableAmount.words(text).contains { sums.contains($0) || means.contains($0) }
    }

    static func summaries(in labels: [String], columns: [TableColumn]) -> Set<Int> {
        let said = labels.map { Set(TableAmount.words($0)) }
        let marks = sums.union(means)
        let items = said.indices.filter { said[$0].isDisjoint(with: marks) }
        return Set(said.indices.filter { row in
            !said[row].isDisjoint(with: marks) && (said[row].isSubset(of: marks.union(joining))
                || columns.contains { isWhole(row, saying: said[row], of: items, in: $0) })
        })
    }

    static func seriesName(_ header: [String], column: Int, taken: inout Set<String>, matches: (String) -> Bool = { _ in false }) -> String {
        let head = header[column].trimmingCharacters(in: .whitespacesAndNewlines)
        let title = head.isEmpty ? "Column \(column + 1)" : head
        var name = title, count = 1
        while !matches(name) && !taken.insert(name).inserted {
            count += 1
            name = "\(title) (\(count))"
        }
        return name
    }

    struct Labels: Equatable, Sendable {
        let naming: Int
        let parts: [Int]
        let names: [Int: String]
        let series: [Int: String]
        let cells: [[String]]

        init?(header: [String], cells: [[String]], order: ChatTableOrder) {
            guard !order.unfinished, cells.count >= 3,
                  let naming = order.columns.firstIndex(where: { column in
                      switch column {
                      case .words(let words): words.contains { !TableAmount.isBlank($0) }
                      case .moments: true
                      case .amounts, .ordinals, .unresolvedAmount: false
                      }
                  }) else { return nil }
            let parts = cells.indices.filter { !order.summaries[naming].contains($0) }
            let named = parts.map { cells[$0][naming] }
            guard parts.count >= 2, Set(named).count == named.count, !named.contains(where: TableAmount.isBlank) else { return nil }
            var series: [Int: String] = [:]
            var taken: Set<String> = []
            for column in order.columns.indices where column != naming {
                switch order.columns[column] {
                case .amounts(let values, _):
                    guard parts.count(where: { values[$0]?.isFinite == true }) >= 2 else { continue }
                case .unresolvedAmount:
                    guard parts.count(where: { !TableAmount.isBlank(cells[$0][column]) }) >= 2 else { continue }
                default: continue
                }
                series[column] = TableChart.seriesName(header, column: column, taken: &taken)
            }
            self.naming = naming
            self.parts = parts
            self.names = Dictionary(uniqueKeysWithValues: zip(parts, named))
            self.series = series
            self.cells = cells
        }

        func point(row: Int, column: Int) -> InHand.Point? {
            guard let name = names[row], let title = series[column] else { return nil }
            let value = cells[row][column]
            guard !TableAmount.isBlank(value) else { return nil }
            return InHand.Point(series: title, x: name, value: value, column: column)
        }
    }

    init?(labels: Labels, order: ChatTableOrder) {
        let parts = labels.parts
        var moments: [Double]?
        if case .moments(let read, wraps: let wraps) = order.columns[labels.naming] {
            moments = Self.flowing(parts.compactMap { read[$0] }, wraps: wraps)
        }
        if let moments, Set(moments).count != parts.count { return nil }

        var measures: [(unit: TableUnit, reach: Double, series: [Series])] = []
        for column in order.columns.indices {
            guard let name = labels.series[column], case .amounts(let amounts, let unit) = order.columns[column] else { continue }
            var values: [Int: Double] = [:]
            for row in parts { if let amount = amounts[row], amount.isFinite { values[row] = amount } }
            let series = Series(column: column, name: name, values: values), reach = values.values.map(abs).max() ?? 0
            if let place = measures.firstIndex(where: { measure in
                measure.unit.shares(unit) && (!unit.isPlain || (max(measure.reach, reach) <= 10 * min(measure.reach, reach)))
            }) {
                measures[place].series.append(series)
                if reach > measures[place].reach { (measures[place].unit, measures[place].reach) = (unit, reach) }
            } else {
                measures.append((unit, reach, [series]))
            }
        }
        let drawn = measures.filter { measure in Set(measure.series.flatMap { $0.values.values }).count > 1 }
        let most = drawn.map { $0.series.count }.max() ?? 0, bars = parts.count * most
        guard !drawn.isEmpty, drawn.count <= Self.mostMeasures else { return nil }
        if moments != nil {
            guard most <= Self.mostLines, parts.count <= Self.mostMoments else { return nil }
            form = .line
        } else {
            guard most <= Self.mostBarSeries, parts.count <= Self.mostNames, bars <= Self.mostBars else { return nil }
            let named = labels.names.values
            let short = named.allSatisfy { $0.count <= Self.standingLength } && named.reduce(0) { $0 + $1.count } <= Self.standingLength * 3
            let whole = parts.allSatisfy { row in drawn[0].series.contains { $0.values[row] != nil } }
            form = short && whole && drawn.count == 1 && parts.count <= Self.standingNames && bars <= Self.standingBars ? .standing : .lying
        }
        self.labels = labels
        self.moments = moments.map { Dictionary(uniqueKeysWithValues: zip(parts, $0)) } ?? [:]
        self.measures = drawn.map { measure in
            Measure(unit: measure.unit, series: measure.series.map { series in
                Series(column: series.column, name: series.name, values: series.values.mapValues { $0 / measure.unit.size })
            })
        }
    }

    public var symbol: String { form == .line ? "chart.xyaxis.line" : "chart.bar" }

    public func holds(_ row: Int) -> Bool { names[row] != nil }

    public func point(row: Int, column: Int) -> InHand.Point? {
        guard measures.contains(where: { $0.series.contains { $0.column == column && $0.values[row] != nil } }) else { return nil }
        return labels.point(row: row, column: column)
    }

    public func row(named name: String) -> Int? { names.first { $0.value == name }?.key }

    func rows(in sequence: [Int]) -> [Int] {
        form == .line ? names.keys.sorted { (moments[$0] ?? 0) < (moments[$1] ?? 0) } : sequence.filter(holds)
    }

    func words(_ row: Int, _ column: Int) -> String {
        labels.cells[row][column]
    }

    private static func isWhole(_ row: Int, saying said: Set<String>, of items: [Int], in column: TableColumn) -> Bool {
        guard case .amounts(let amounts, let unit) = column, let whole = amounts[row] else { return false }
        let others = items.compactMap { amounts[$0] }
        guard others.count >= 2 else { return false }
        let sum = others.reduce(0, +), count = Double(others.count)
        let places = (0...6).first { places in
            (others + [whole]).allSatisfy { amount in
                let scaled = abs(amount / unit.size) * pow(10, Double(places))
                return abs(scaled - scaled.rounded()) <= 1e-6 * max(1, scaled)
            }
        } ?? 6
        let step = unit.size / pow(10, Double(places))
        return !said.isDisjoint(with: sums) && abs(whole - sum) <= max(step * count / 2, abs(whole) * 0.005)
            || !said.isDisjoint(with: means) && abs(whole - sum / count) <= step
    }

    private static func flowing(_ moments: [Double], wraps: Double?) -> [Double] {
        guard let wraps, let first = moments.first, let last = moments.last, let low = moments.min(), let high = moments.max() else { return moments }
        let steps = zip(moments, moments.dropFirst()).map { $1 - $0 }
        var turned = moments
        if last < first, steps.count(where: { $0 < 0 }) == 1, let fall = steps.firstIndex(where: { $0 < 0 }) {
            for place in (fall + 1)..<moments.count { turned[place] += wraps }
        } else if last > first, steps.count(where: { $0 > 0 }) == 1, let rise = steps.firstIndex(where: { $0 > 0 }) {
            for place in 0...rise { turned[place] += wraps }
        } else { return moments }
        guard let start = turned.min(), let end = turned.max(), end - start <= high - low else { return moments }
        return turned
    }
}
