import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+ChartValidation.swift` | Chart block validation: its mark, axis words and series (points given, or a bind into one list of its reads on a line, bar, area or point chart; a series' palette ink 1 to 12, refused on a sector or cell chart; a band of low and high, both or neither, low at most high, only on a line, point or unstacked area chart), a sector's one series of parts, its stack, its grid, legend and tick hints, its highlight (one of its series, on a chart of several with an x axis), link (one short line, on a chart with an x axis) and multiples (true only on a line or point chart of several series, never with ticks, legend true or a callout; false always accepted), and its reference lines and bands, x ranges (span) and callouts (at, with its words), each fault collected at its path with the shape it takes, a series or reference that is not an object skipped alone, an invalid series list skipping none of the checks beside it, and a bound series' name and bind (a field that takes another list than the first named with both), each tick axis, and a reference's label and tone each judged on its own |

extension PartFace {
    private static func boundSeries(_ fields: [String: JSONValue], at path: Path, _ faults: Faults) {
        let shape = "A bound chart series is {name, bind:{y, x?, low?, high?}, ink?}: y a path taking each element of one list of the reads, "
            + "such as reads.cpu.past[].value.percent, x one into the same list (left out, x counts the elements in order), low and "
            + "high together the band around each y; it draws at most \(Chart.pointLimit) points. " + Binder.shape
        let name = fields["name"]?.stringValue ?? ""
        for stray in Set(fields.keys).subtracting(["name", "bind", "ink", "about"]).sorted() {
            faults.add(path[stray], "is not a field of a bound series, which is {name, bind:{y, x?, low?, high?}, ink?, about?}.", teach: shape)
        }
        if name.isEmpty || name.count > Chart.wordLimit || name.contains(where: \.isNewline) {
            faults.add(path["name"], "is one line of at most \(Chart.wordLimit) characters.", teach: shape)
        }
        guard case .object(let bind)? = fields["bind"], bind["y"] != nil, Set(bind.keys).isSubset(of: ["x", "y", "low", "high"]),
              (bind["low"] == nil) == (bind["high"] == nil) else {
            return faults.add(path["bind"], "is {y, x?, low?, high?}, low and high both or neither.", teach: shape)
        }
        var list: (field: String, path: Binder.Path)?
        for (field, given) in bind.sorted(by: { $0.key < $1.key }) {
            guard case .string(let text) = given else {
                faults.add(path["bind"][field], "bind.\(field) is a path.", teach: shape)
                continue
            }
            switch Binder.parse(text, list: true) {
            case .failure(let refusal): faults.add(path["bind"][field], "bind.\(field): " + refusal.words)
            case .success(let parsed):
                if let list, list.path.read != parsed.read || list.path.head != parsed.head {
                    faults.add(path["bind"][field], "bind.\(field) takes another list than bind.\(list.field); every field of a bound series binds into one list.", teach: shape)
                }
                if list == nil { list = (field, parsed) }
            }
        }
    }

    static func validateFaceChart(_ block: [String: JSONValue], at path: Path, _ faults: Faults) {
        let shape = "A chart block is {kind:\"chart\", key, chart:{mark:line|bar|area|point|sector|cell, x?, y?, "
            + "series:[{name, points:[[x, y] or [x, y, low, high]], ink?, about?} or {name, bind:{y, x?, low?, high?}, ink?, about?}], stack?, grid?, "
            + "legend?, ticks?:{x?, y?}, marks?, highlight?, link?, multiples?}}: 1–8 series with unique names, 1–512 points each, "
            + "every x a finite number or every x a label, each y a finite number, low and high a band around y (low at most high) on a "
            + "line, point or unstacked area chart, ink 1 to 12 a series' hue (not on a sector or cell chart) from the palette, highlight one series' name drawn in its "
            + "hue with every other series grey, link a name (at most \(Chart.linkLimit) characters) charts in one face share so "
            + "pointing at one shows the reading at the same x on all, multiples true to draw each series of a line or point chart "
            + "as its own small chart on one shared y and x scale (with its references, but no callout, ticks or legend), about one name for a series "
            + "or {<name>: <x>} for its points, and names, labels and axis words one line of at most 80 characters."
        func bad(_ place: Path, _ words: String) { faults.add(place, words, teach: shape) }
        for stray in Set(block.keys).subtracting(["kind", "key", "about", "chart"]).sorted() { bad(path[stray], "is not a field of a chart block.") }
        guard case .object(let chart)? = block["chart"] else { return bad(path["chart"], "should be an object.") }
        let at = path["chart"]
        for stray in Set(chart.keys).subtracting(["mark", "x", "y", "series", "stack", "grid", "legend", "ticks", "marks", "highlight", "link",
                                                  "multiples"]).sorted() {
            bad(at[stray], "is not a field of a chart.")
        }
        let mark = chart["mark"]?.stringValue ?? ""
        let marked = Chart.marks.contains(mark)
        if !marked { bad(at["mark"], "is " + Chart.marks.joined(separator: ", ") + ".") }
        for axis in ["x", "y"] where chart[axis] != nil && !chartWords(chart[axis]) { bad(at[axis], "is one line of at most 80 characters.") }
        var series: [JSONValue]?
        if case .array(let given)? = chart["series"], (1...Chart.seriesLimit).contains(given.count) {
            series = given
        } else {
            bad(at["series"], "is a list of 1 to \(Chart.seriesLimit) series.")
        }
        let labelled = validateSeries(series ?? [], mark: mark, stack: chart["stack"], at: at, faults, bad)
        validateSeriesDisplay(chart, series: series ?? [], mark: mark, at: at, bad)
        validateChartAxes(chart, series: series, mark: mark, labelled: labelled, at: at, faults)
        validateReferences(chart, mark: mark, labelled: labelled, at: at, faults)
    }

    private static func chartWords(_ value: JSONValue?) -> Bool {
        guard case .string(let text)? = value else { return false }
        return !text.isEmpty && text.count <= Chart.wordLimit && !text.contains(where: \.isNewline)
    }
    private static func chartNumber(_ value: JSONValue?) -> Bool {
        switch value {
        case .int?: true
        case .double(let number)?: number.isFinite
        default: false
        }
    }

    private static func validateSeries(_ series: [JSONValue], mark: String, stack: JSONValue?, at: Path,
                                       _ faults: Faults, _ bad: (Path, String) -> Void) -> Bool? {
        var names: Set<String> = []
        var labelled: Bool?
        var banded = false
        for (index, entry) in series.enumerated() {
            let place = at["series"][index]
            if case .object(let fields) = entry, let ink = fields["ink"] {
                if mark == "sector" || mark == "cell" {
                    bad(place["ink"], "A \(mark) chart draws its own hues, so its series takes no ink.")
                } else if ink.strictInt.map({ Chart.inks.contains($0) }) != true {
                    bad(place["ink"], "is a whole number from 1 to 12: the series' hue in the palette.")
                }
            }
            if case .object(let fields) = entry { walkSeriesAbout(fields["about"], points: fields["points"], at: place["about"], faults) }
            if case .object(let fields) = entry, fields["bind"] != nil {
                if mark == "sector" || mark == "cell" {
                    faults.add(place["bind"], "A \(mark) chart takes its points as given, not bound: a bind draws on a line, bar, area or point chart.")
                }
                boundSeries(fields, at: place, faults)
                if fields["bind"]?.objectValue?["low"] != nil { banded = true }
                if let name = fields["name"]?.stringValue, !names.insert(name).inserted { bad(place["name"], "Series names are unique.") }
                continue
            }
            guard case .object(let fields) = entry else {
                bad(place, "is {name, points:[[x, y]], ink?} or {name, bind:{y, x?}, ink?}.")
                continue
            }
            if Set(fields.keys).subtracting(["ink", "about"]) != ["name", "points"] { bad(place, "holds exactly name and points, or name and bind, and ink if it picks one.") }
            if !chartWords(fields["name"]) {
                bad(place["name"], "is one line of at most 80 characters.")
            } else if let name = fields["name"]?.stringValue, !names.insert(name).inserted {
                bad(place["name"], "Series names are unique.")
            }
            guard case .array(let points)? = fields["points"], (1...Chart.pointLimit).contains(points.count) else {
                bad(place["points"], "is a list of 1 to \(Chart.pointLimit) [x, y] points.")
                continue
            }
            for (spot, point) in points.enumerated() {
                let here = place["points"][spot]
                guard case .array(let pair) = point, pair.count == 2 || pair.count == 4, pair.dropFirst().allSatisfy({ chartNumber($0) }) else {
                    bad(here, "is [x, y] or [x, y, low, high], y, low and high finite numbers.")
                    continue
                }
                if pair.count == 4 {
                    banded = true
                    if let low = canvasNumber(pair[2]), let high = canvasNumber(pair[3]), low > high {
                        bad(here, "has a low above its high; a band runs from low up to high.")
                    }
                }
                let label = pair[0].stringValue != nil
                guard label ? chartWords(pair[0]) : chartNumber(pair[0]) else {
                    bad(here, "has an x that is neither a finite number nor one line of at most 80 characters.")
                    continue
                }
                guard labelled.map({ $0 == label }) != false else {
                    bad(here, "has an x of another kind than the chart's first: every x a finite number or every x a label.")
                    continue
                }
                labelled = label
            }
        }
        let stacked = mark == "area" && series.count > 1 && stack?.stringValue != "grouped"
        if banded, Chart.marks.contains(mark), !Chart.banded.contains(mark) || stacked {
            bad(at["series"], "A band (low and high) draws around a line, point or area series; a stacked area chart, a bar, sector or "
                + "cell chart takes none (stack:\"grouped\" lets areas carry one).")
        }
        return labelled
    }

    private static func validateSeriesDisplay(_ chart: [String: JSONValue], series: [JSONValue], mark: String,
                                              at: Path, _ bad: (Path, String) -> Void) {
        if let given = chart["highlight"] {
            let named = series.compactMap { $0.objectValue?["name"]?.stringValue }
            if given.stringValue.map({ named.contains($0) }) != true || mark == "sector" || mark == "cell" || named.count < 2 {
                bad(at["highlight"], "names one of the chart's series, on a line, bar, area or point chart of several: it keeps its hue and "
                    + "every other series turns grey.")
            }
        }
        if let given = chart["link"] {
            if !chartWords(given) || (given.stringValue?.count ?? 0) > Chart.linkLimit {
                bad(at["link"], "is one line of at most \(Chart.linkLimit) characters, the same in every chart whose pointer moves with this one.")
            } else if mark == "sector" || mark == "cell" {
                bad(at["link"], "links a chart with an x axis; a sector or cell chart has none.")
            }
        }
        if let given = chart["multiples"] {
            if given.boolValue == nil {
                bad(at["multiples"], "is true or false.")
            } else if given.boolValue == true {
                if !Chart.multiplied.contains(mark) {
                    bad(at["multiples"], "draws a line or point chart as small multiples; a bar or area chart takes none, since a renderer "
                        + "that predates them would stack its series into totals that were never given.")
                }
                if series.count < 2 { bad(at["multiples"], "draws each series of several as its own small chart; this chart has one.") }
                if chart["ticks"] != nil { bad(at["ticks"], "Small multiples draw only their shared y scale's two ends, so they take no ticks.") }
                if chart["legend"]?.boolValue == true {
                    bad(at["legend"], "Small multiples name each series over its own chart, so they take no legend.")
                }
                let callouts = (chart["marks"]?.arrayValue ?? []).contains { $0.objectValue?["at"] != nil }
                if callouts {
                    bad(at["marks"], "A callout marks one point of one series; small multiples draw each series apart, so they take lines, "
                        + "bands and ranges but no callout.")
                }
            }
        }
    }

    private static func validateChartAxes(_ chart: [String: JSONValue], series: [JSONValue]?, mark: String,
                                         labelled: Bool?, at: Path, _ faults: Faults) {
        if mark == "sector", let series {
            let parts = series.first?.objectValue?["points"]?.arrayValue ?? []
            let values = parts.compactMap { $0.arrayValue?.last.flatMap { canvasNumber($0) } }
            let total = values.reduce(0, +)
            if series.count != 1 || parts.count > Chart.partLimit || labelled != true || !values.allSatisfy({ $0 >= 0 }) || !total.isFinite || total <= 0 {
                faults.add(at["series"], "A sector chart is parts of one whole: one series of 1 to \(Chart.partLimit) "
                    + "[label, value] points, each label words and each value 0 or more, their total finite and above 0, drawn as a ring with "
                    + "the total in its middle.")
            }
        }
        if mark == "cell" {
            for (index, entry) in (series ?? []).enumerated() {
                let xs = (entry.objectValue?["points"]?.arrayValue ?? []).compactMap { $0.arrayValue?.first }
                if Set(xs).count != xs.count {
                    faults.add(at["series"][index]["points"], "A cell chart is a grid: each series one row, each x at most once in its row.")
                }
            }
        }
        if let stack = chart["stack"], !Chart.stacks.contains(stack.stringValue ?? "")
            || (Chart.marks.contains(mark) && !["bar", "area"].contains(mark)) || series.map({ $0.count < 2 }) == true {
            faults.add(at["stack"], "A chart's stack is " + Chart.stacks.joined(separator: ", ")
                + ", for a bar or area chart of several series: stacked sums them (the default), grouped sets bars side by side and "
                + "lets areas overlap, normalized draws each x as shares of 100%.")
        }
        for flag in ["grid", "legend"] where chart[flag] != nil && chart[flag]?.boolValue == nil {
            faults.add(at[flag], "A chart's \(flag) is true or false.")
        }
        if let ticks = chart["ticks"] {
            let counts = "A chart's ticks is {x?, y?}: about how many marks each axis shows, a whole number from 2 to 12."
            if case .object(let axes) = ticks, !axes.isEmpty {
                for (axis, count) in axes.sorted(by: { $0.key < $1.key })
                where !["x", "y"].contains(axis) || count.strictInt.map({ Chart.tickCounts.contains($0) }) != true {
                    faults.add(at["ticks"][axis], counts)
                }
            } else {
                faults.add(at["ticks"], counts)
            }
        }
    }

    private static func validateReferences(_ chart: [String: JSONValue], mark: String, labelled: Bool?, at: Path, _ faults: Faults) {
        guard let given = chart["marks"] else { return }
        guard mark != "sector", mark != "cell" else {
            return faults.add(at["marks"], "A \(mark) chart takes no marks: a reference line or band lies on an axis of numbers, "
                + "which a line, bar, area or point chart has.")
        }
        let references = "A chart's marks holds at most \(Chart.referenceLimit) references, each with about? too: {y, label?, tone?} a line across at y, {from, to, label?, tone?} "
            + "a band between two y values, {x, label?, tone?} a line up at x, {span:[x, x], label?, tone?} a shaded range between two "
            + "x values, {at:[x, y], label, tone?} a callout with its words at that point (each x a number or a label, as the chart's x "
            + "is); tone is " + Chart.tones.joined(separator: ", ") + "."
        guard case .array(let listed) = given, listed.count <= Chart.referenceLimit else {
            return faults.add(at["marks"], "is a list of at most \(Chart.referenceLimit) references.", teach: references)
        }
        for (index, reference) in listed.enumerated() {
            let place = at["marks"][index]
            guard case .object(let fields) = reference else {
                faults.add(place, "is an object.", teach: references)
                continue
            }
            if fields["label"] != nil, !chartWords(fields["label"]) {
                faults.add(place["label"], "is no line of at most 80 characters.", teach: references)
            }
            if let tone = fields["tone"], !Chart.tones.contains(tone.stringValue ?? "") {
                faults.add(place["tone"], "is a tone it does not take.", teach: references)
            }
            let placed = Set(fields.keys).subtracting(["label", "tone", "about", "control"])
            if let control = fields["control"], control.stringValue?.isEmpty != false ||
                !(placed == ["y"] || (placed == ["x"] && chartNumber(fields["x"]))) {
                faults.add(place["control"], "Only a numeric x or y line takes control, the row id of its slider.", teach: references)
            }
            walkAbout(fields["about"], at: place["about"], faults)
            guard placed == ["y"] || placed == ["from", "to"] || placed == ["x"] || placed == ["span"] || placed == ["at"] else {
                faults.add(place, "is one of five shapes.", teach: references)
                continue
            }
            func across(_ value: JSONValue?) -> Bool {
                let label = value?.stringValue != nil
                return (label ? chartWords(value) : chartNumber(value)) && labelled.map({ $0 == label }) != false
            }
            if placed == ["x"], !across(fields["x"]) {
                faults.add(place["x"], "puts x where the chart has none of its kind.", teach: references)
            }
            if placed == ["span"] {
                let ends = fields["span"]?.arrayValue ?? []
                if ends.count != 2 || !ends.allSatisfy({ across($0) }) || (ends.first?.stringValue == nil) != (ends.last?.stringValue == nil) {
                    faults.add(place["span"], "is [x, x], two x values of the chart's own kind.", teach: references)
                }
            }
            if placed == ["at"] {
                let pair = fields["at"]?.arrayValue ?? []
                if pair.count != 2 || !across(pair.first) || !chartNumber(pair.last) {
                    faults.add(place["at"], "is [x, y], an x of the chart's own kind and a finite y.", teach: references)
                }
                if fields["label"] == nil { faults.add(place["label"], "A callout says its words in label.", teach: references) }
            }
            for side in placed.sorted() where !["x", "span", "at"].contains(side) && !chartNumber(fields[side]) {
                faults.add(place[side], "is no finite number.", teach: references)
            }
        }
    }
}
