import Foundation
// Blueprint: | `PartFace+Composition.swift` | Compositions as one family: the block kinds that are finished parts the agent fills with data (stat, gauge, status table, timeline), a face's binds (theirs, a chart series' and a view's src) resolved against its reads with what did not resolve kept on its block, a stat with no trace of its own tracing its drawn values from the face last drawn, the reads its binds name, a composition's reading (with those binds named, the first six and how many more), and the number and change words they share |

extension PartFace {
    public static let compositions: Set<String> = ["stat", "gauge", "table", "timeline"]

    public static let unresolvedShown = 6

    public func binding(reads: Value?) -> PartFace {
        var binder = Binder(reads: reads)
        var face = self
        for index in face.sections.indices {
            guard var block = face.sections[index].block,
                  Self.compositions.contains(block.kind) || block.chart != nil || block.view?.bind != nil else { continue }
            let before = binder.unbound.count
            binder.at(block.key)
            if let stat = block.stat { block.stat = stat.bound(&binder) }
            if let gauge = block.gauge { block.gauge = gauge.bound(&binder) }
            if let table = block.table { block.table = table.bound(&binder) }
            if let timeline = block.timeline { block.timeline = timeline.bound(&binder) }
            if let view = block.view { block.view = view.bound(&binder) }
            if let chart = block.chart { block.chart = chart.bound(&binder) }
            let missed = Array(binder.unbound.dropFirst(before))
            block.unresolved = missed.isEmpty ? nil : missed
            face.sections[index].block = block
        }
        return face
    }

    public func traced(after prior: PartFace?) -> PartFace {
        var drawn: [String: [Double]] = [:]
        for block in prior?.sections.compactMap(\.block) ?? [] { if let trace = block.stat?.trace { drawn[block.key] = trace } }
        var face = self
        for index in face.sections.indices {
            guard var block = face.sections[index].block, var stat = block.stat, stat.trace == nil,
                  let value = stat.value?.doubleValue, value.isFinite else { continue }
            let line = drawn[block.key] ?? []
            stat.trace = line.last == value ? line : Array((line + [value]).suffix(Stat.traceLimit))
            block.stat = stat
            face.sections[index].block = block
        }
        return face
    }

    public var boundReads: Set<String> {
        var paths: [String] = []
        for block in sections.compactMap(\.block) where Self.compositions.contains(block.kind) || block.chart != nil {
            paths += (block.stat?.bind ?? [:]).values
            paths += (block.gauge?.bind ?? [:]).values
            paths += (block.table?.bind ?? [:]).values
            for row in block.table?.rows ?? [] { paths += (row.bind ?? [:]).values }
            paths += (block.timeline?.bind ?? [:]).values
            for series in block.chart?.series ?? [] { paths += (series.bind ?? [:]).values }
        }
        for block in sections.compactMap(\.block) { paths += (block.view?.bind ?? [:]).values }
        return Set(paths.compactMap { path in
            let segments = path.split(separator: ".", maxSplits: 2)
            return segments.count == 3 && segments[0] == "reads" ? String(segments[1]) : nil
        })
    }

    static func figure(_ number: Double, digits: Int?) -> String {
        let places = digits ?? (number.rounded() == number ? 0 : abs(number) < 10 ? 2 : abs(number) < 100 ? 1 : 0)
        return number.formatted(.number.precision(.fractionLength(0...max(0, min(6, places)))))
    }

    static func signed(_ number: Double, digits: Int?) -> String {
        let words = figure(abs(number), digits: digits)
        guard words.contains(where: { $0.isNumber && $0 != "0" }) else { return words }
        return (number < 0 ? "\u{2212}" : "+") + words
    }

    static func figure(_ value: Value?, digits: Int?) -> String? {
        switch value {
        case .string(let text)?: text
        case .some(let other): other.doubleValue.map { figure($0, digits: digits) }
        case nil: nil
        }
    }

    static func asOf(_ stale: [String: String]?) -> String? {
        guard let stale, !stale.isEmpty else { return nil }
        let times = stale.values.filter { !$0.isEmpty }.sorted()
        return times.first.map { "stale, as of " + $0 } ?? "stale"
    }
}

extension PartFace.Block {
    public var composedReading: [String]? {
        let lines: [String]
        if kind == "stat", let stat { lines = stat.reading }
        else if kind == "gauge", let gauge { lines = gauge.reading }
        else if kind == "table", let table { lines = table.reading }
        else if kind == "timeline", let timeline { lines = timeline.reading }
        else if kind == "view", let view { lines = view.reading }
        else { return nil }
        return lines + unresolvedReading
    }

    public var unresolvedReading: [String] {
        guard let unresolved, !unresolved.isEmpty else { return [] }
        let shown = unresolved.prefix(PartFace.unresolvedShown).map { "- " + $0 }
        let rest = unresolved.count - shown.count
        return ["These binds did not resolve, so what they fill shows its empty state, never a guess:"] + shown
            + (rest > 0 ? ["- and \(rest) more like them"] : [])
    }
}
