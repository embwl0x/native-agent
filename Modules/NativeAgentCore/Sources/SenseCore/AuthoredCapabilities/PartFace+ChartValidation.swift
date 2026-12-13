import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+ChartValidation.swift` | Chart block validation: its mark, axis words and series (points given, or a bind into one list of its reads on a line, bar, area or point chart), a sector's one series of parts, its stack, its grid, legend and tick hints, and its reference lines and bands, each fault collected at its path with the shape it takes, a series or reference that is not an object skipped alone, an invalid series list skipping none of the checks beside it, and a bound series' name and bind, each tick axis, and a reference's label and tone each judged on its own |

extension PartFace {
    private static func boundSeries(_ fields: [String: JSONValue], at path: Path, _ faults: Faults) {
        let shape = "A bound chart series is {name, bind:{y, x?}}: y a path taking each element of one list of the reads, such as "
            + "reads.cpu.past[].value.percent, and x one into the same list (left out, x counts the elements in order); it draws at most "
            + "\(Chart.pointLimit) points. " + Binder.shape
        let name = fields["name"]?.stringValue ?? ""
        for stray in Set(fields.keys).subtracting(["name", "bind"]).sorted() {
            faults.add(path[stray], "is not a field of a bound series, which is {name, bind:{y, x?}}.", teach: shape)
        }
        if name.isEmpty || name.count > Chart.wordLimit || name.contains(where: \.isNewline) {
            faults.add(path["name"], "is one line of at most \(Chart.wordLimit) characters.", teach: shape)
        }
        guard case .object(let bind)? = fields["bind"], bind["y"] != nil, Set(bind.keys).isSubset(of: ["x", "y"]) else {
            return faults.add(path["bind"], "is {y, x?}.", teach: shape)
        }
        var list: Binder.Path?
        for (field, given) in bind.sorted(by: { $0.key < $1.key }) {
            guard case .string(let text) = given else {
                faults.add(path["bind"][field], "bind.\(field) is a path.", teach: shape)
                continue
            }
            switch Binder.parse(text, list: true) {
            case .failure(let refusal): faults.add(path["bind"][field], "bind.\(field): " + refusal.words)
            case .success(let parsed):
                if let list, list.read != parsed.read || list.head != parsed.head {
                    faults.add(path["bind"], "bind.x and bind.y take different lists; both bind into one.", teach: shape)
                }
                list = parsed
            }
        }
    }

    static func validateFaceChart(_ block: [String: JSONValue], at path: Path, _ faults: Faults) {
        let shape = "A chart block is {kind:\"chart\", key, chart:{mark:line|bar|area|point|sector|cell, x?, y?, "
            + "series:[{name, points:[[x, y]]} or {name, bind:{y, x?}}], stack?, grid?, legend?, ticks?:{x?, y?}, marks?}}: 1–8 series with unique names, 1–512 points each, "
            + "every x a finite number or every x a label, each y a finite number, and names, labels and axis words one line of at most 80 characters."
        func bad(_ place: Path, _ words: String) { faults.add(place, words, teach: shape) }
        func words(_ value: JSONValue?) -> Bool {
            guard case .string(let text)? = value else { return false }
            return !text.isEmpty && text.count <= Chart.wordLimit && !text.contains(where: \.isNewline)
        }
        func number(_ value: JSONValue?) -> Bool {
            switch value {
            case .int?: true
            case .double(let number)?: number.isFinite
            default: false
            }
        }
        for stray in Set(block.keys).subtracting(["kind", "key", "chart"]).sorted() { bad(path[stray], "is not a field of a chart block.") }
        guard case .object(let chart)? = block["chart"] else { return bad(path["chart"], "should be an object.") }
        let at = path["chart"]
        for stray in Set(chart.keys).subtracting(["mark", "x", "y", "series", "stack", "grid", "legend", "ticks", "marks"]).sorted() {
            bad(at[stray], "is not a field of a chart.")
        }
        let mark = chart["mark"]?.stringValue ?? ""
        let marked = Chart.marks.contains(mark)
        if !marked { bad(at["mark"], "is " + Chart.marks.joined(separator: ", ") + ".") }
        for axis in ["x", "y"] where chart[axis] != nil && !words(chart[axis]) { bad(at[axis], "is one line of at most 80 characters.") }
        var series: [JSONValue]?
        if case .array(let given)? = chart["series"], (1...Chart.seriesLimit).contains(given.count) {
            series = given
        } else {
            bad(at["series"], "is a list of 1 to \(Chart.seriesLimit) series.")
        }
        var names: Set<String> = []
        var labelled: Bool?
        for (index, entry) in (series ?? []).enumerated() {
            let place = at["series"][index]
            if case .object(let fields) = entry, fields["bind"] != nil {
                if mark == "sector" || mark == "cell" {
                    faults.add(place["bind"], "A \(mark) chart takes its points as given, not bound: a bind draws on a line, bar, area or point chart.")
                }
                boundSeries(fields, at: place, faults)
                if let name = fields["name"]?.stringValue, !names.insert(name).inserted { bad(place["name"], "Series names are unique.") }
                continue
            }
            guard case .object(let fields) = entry else {
                bad(place, "is {name, points:[[x, y]]} or {name, bind:{y, x?}}.")
                continue
            }
            if Set(fields.keys) != ["name", "points"] { bad(place, "holds exactly name and points, or name and bind.") }
            if !words(fields["name"]) {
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
                guard case .array(let pair) = point, pair.count == 2, number(pair[1]) else {
                    bad(here, "is [x, y], y a finite number.")
                    continue
                }
                let label = pair[0].stringValue != nil
                guard label ? words(pair[0]) : number(pair[0]) else {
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
            || (marked && !["bar", "area"].contains(mark)) || series.map({ $0.count < 2 }) == true {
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
        guard let given = chart["marks"] else { return }
        guard mark != "sector", mark != "cell" else {
            return faults.add(at["marks"], "A \(mark) chart takes no marks: a reference line or band lies on an axis of numbers, "
                + "which a line, bar, area or point chart has.")
        }
        let references = "A chart's marks holds at most \(Chart.referenceLimit) references: {y, label?, tone?} a line across at y, {from, to, label?, tone?} "
            + "a band between two y values, {x, label?, tone?} a line up at x (a number or a label, as the chart's x is); tone is "
            + Chart.tones.joined(separator: ", ") + "."
        guard case .array(let listed) = given, listed.count <= Chart.referenceLimit else {
            return faults.add(at["marks"], "is a list of at most \(Chart.referenceLimit) references.", teach: references)
        }
        for (index, reference) in listed.enumerated() {
            let place = at["marks"][index]
            guard case .object(let fields) = reference else {
                faults.add(place, "is an object.", teach: references)
                continue
            }
            if fields["label"] != nil, !words(fields["label"]) {
                faults.add(place["label"], "is no line of at most 80 characters.", teach: references)
            }
            if let tone = fields["tone"], !Chart.tones.contains(tone.stringValue ?? "") {
                faults.add(place["tone"], "is a tone it does not take.", teach: references)
            }
            let placed = Set(fields.keys).subtracting(["label", "tone"])
            guard placed == ["y"] || placed == ["from", "to"] || placed == ["x"] else {
                faults.add(place, "is one of three shapes.", teach: references)
                continue
            }
            if placed == ["x"] {
                let label = fields["x"]?.stringValue != nil
                if !(label ? words(fields["x"]) : number(fields["x"])) || labelled.map({ $0 == label }) == false {
                    faults.add(place["x"], "puts x where the chart has none of its kind.", teach: references)
                }
            }
            for side in placed.sorted() where side != "x" && !number(fields[side]) {
                faults.add(place[side], "is no finite number.", teach: references)
            }
        }
    }
}
