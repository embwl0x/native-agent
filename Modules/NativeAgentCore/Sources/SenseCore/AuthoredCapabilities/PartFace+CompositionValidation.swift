import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+CompositionValidation.swift` | Composition block validation (stat, gauge, status table, timeline; a new face's block of those kinds refused at admission without its payload, a saved packet's still decoded as before): each field's kind and bounds, a value or a bind for what it must show, a stat's trace a list of numbers or a bind into one list, a stat's tone (good, warn or bad) and better (up or down), a gauge's form (dial, ring or bar), its warn, critical and target within each end it gives (a min left out being 0) with critical past warn (judged only when low_is_bad is a Boolean or left out) and its zones' words (normal, and warn and critical only beside their lines), a timeline event's end (an ISO 8601 instant or clock time of the same kind as its time, not before it, every span in one timeline of one kind) and tone (good, warn or bad), its bind taking time and words with end and tone optional, each bind's field and path, a table's or timeline's rows given or taken from one list (never both, never two lists), every fault collected at its path, naming what is wrong (never a supplied value or path) and the fields allowed for a stray key and otherwise the composition’s shape with an example |

extension PartFace {
    static func validateFaceComposition(_ block: [String: JSONValue], kind: String, at path: Path, _ faults: Faults) {
        let shape = switch kind {
        case "stat": Stat.shape
        case "gauge": Gauge.shape
        case "table": StatusTable.shape
        default: Timeline.shape
        }
        let check = CompositionCheck(kind: kind, shape: shape, faults: faults)
        for stray in Set(block.keys).subtracting(["kind", "key", "about", kind]).sorted() {
            faults.add(path[stray], "A \(kind) block holds only kind, key, about and \(kind).", remove: true)
        }
        if block["key"]?.stringValue?.trimmingCharacters(in: .whitespaces).isEmpty != false {
            check.refused(path["key"], "A \(kind) block names its key, unique in its face.")
        }
        guard case .object(let fields)? = block[kind] else { return check.refused(path[kind], "Its \(kind) is an object holding its fields.") }
        let at = path[kind]
        switch kind {
        case "stat": check.stat(fields, at: at)
        case "gauge": check.gauge(fields, at: at)
        case "table": check.table(fields, at: at)
        default: check.timeline(fields, at: at)
        }
    }
}

private struct CompositionCheck {
    typealias Path = PartFace.Path
    let kind: String
    let shape: String
    let faults: PartFace.Faults

    func refused(_ place: Path, _ words: String) { faults.add(place, words, teach: shape) }

    func only(_ fields: [String: JSONValue], _ allowed: Set<String>, _ what: String, at place: Path) {
        for stray in Set(fields.keys).subtracting(allowed).sorted() {
            faults.add(place[stray], what + " holds only " + allowed.sorted().joined(separator: ", ") + ".", remove: true)
        }
    }

    func words(_ value: JSONValue?, _ what: String, at place: Path, limit: Int) {
        guard let value else { return }
        guard case .string(let text) = value, !text.trimmingCharacters(in: .whitespaces).isEmpty, text.count <= limit,
              !text.contains(where: \.isNewline) else {
            return refused(place, "\(what) is one line of words, at most \(limit) characters.")
        }
    }

    func number(_ value: JSONValue?, _ what: String, at place: Path) -> Double? {
        switch value {
        case nil: return nil
        case .int(let whole)?: return Double(whole)
        case .double(let real)? where real.isFinite: return real
        default:
            refused(place, "\(what) is a finite number.")
            return nil
        }
    }

    func figure(_ value: JSONValue?, _ what: String, at place: Path) {
        guard let value else { return }
        if case .string = value { words(value, what, at: place, limit: PartFace.Stat.valueLimit) } else { _ = number(value, what, at: place) }
    }

    func digits(_ value: JSONValue?, at place: Path) {
        guard let value else { return }
        guard case .int(let whole) = value, (0...6).contains(whole) else { return refused(place, "\(kind).digits is a whole number from 0 to 6.") }
    }

    func binds(_ value: JSONValue?, _ what: String, at place: Path, allowed: Set<String>, list: Bool) -> Set<String> {
        guard let value else { return [] }
        guard case .object(let entries) = value, !entries.isEmpty else {
            refused(place, "\(what) maps each field it binds (" + allowed.sorted().joined(separator: ", ") + ") to a path. " + PartFace.Binder.shape)
            return []
        }
        var source: (field: String, path: PartFace.Binder.Path)?
        for (field, given) in entries.sorted(by: { $0.key < $1.key }) {
            let named = what + "." + field
            guard allowed.contains(field) else {
                refused(place[field], "\(what) binds only " + allowed.sorted().joined(separator: ", ") + ".")
                continue
            }
            guard case .string(let text) = given else {
                refused(place[field], "\(named) is a path such as reads.cpu.value.percent.")
                continue
            }
            switch PartFace.Binder.parse(text, list: list) {
            case .failure(let refusal): refused(place[field], "\(named): " + refusal.words)
            case .success(let parsed):
                guard list else { continue }
                if let source, source.path.read != parsed.read || source.path.head != parsed.head {
                    refused(place[field], "\(named) takes a different list from \(what).\(source.field); every field binds into one list, "
                        + "so each row is one element of it.")
                }
                source = (field: field, path: parsed)
            }
        }
        return Set(entries.keys)
    }

    func choice(_ value: JSONValue?, _ allowed: [String], _ words: String, at place: Path) {
        guard let value else { return }
        if !allowed.contains(value.stringValue ?? "") { refused(place, words) }
    }

    func stat(_ fields: [String: JSONValue], at place: Path) {
        only(fields, PartFace.Stat.fields, "A stat", at: place)
        choice(fields["tone"], PartFace.Stat.tones, "stat.tone is good, warn or bad: the state its figure wears.", at: place["tone"])
        choice(fields["better"], PartFace.Stat.betters, "stat.better is up or down: the way its delta is good.", at: place["better"])
        words(fields["label"], "stat.label", at: place["label"], limit: 80)
        words(fields["unit"], "stat.unit", at: place["unit"], limit: 16)
        words(fields["since"], "stat.since", at: place["since"], limit: 40)
        figure(fields["value"], "stat.value", at: place["value"])
        _ = number(fields["delta"], "stat.delta", at: place["delta"])
        digits(fields["digits"], at: place["digits"])
        if let trace = fields["trace"] {
            if case .array(let numbers) = trace, numbers.count <= PartFace.Stat.traceLimit {
                for (index, number) in numbers.enumerated() { _ = self.number(number, "stat.trace[\(index)]", at: place["trace"][index]) }
            } else {
                refused(place["trace"], "stat.trace is a list of at most \(PartFace.Stat.traceLimit) numbers, oldest first.")
            }
        }
        var plain = fields["bind"]?.objectValue
        if let trace = plain?.removeValue(forKey: "trace") {
            _ = binds(.object(["trace": trace]), "stat.bind", at: place["bind"], allowed: ["trace"], list: true)
        }
        let given: JSONValue? = if let plain { plain.isEmpty ? nil : .object(plain) } else { fields["bind"] }
        let bound = binds(given, "stat.bind", at: place["bind"], allowed: PartFace.Stat.binds, list: false)
        if fields["value"] == nil, !bound.contains("value") { refused(place["value"], "A stat shows its value or binds it; this one does neither.") }
    }

    func gauge(_ fields: [String: JSONValue], at place: Path) {
        only(fields, PartFace.Gauge.fields, "A gauge", at: place)
        words(fields["label"], "gauge.label", at: place["label"], limit: 80)
        words(fields["unit"], "gauge.unit", at: place["unit"], limit: 16)
        _ = number(fields["value"], "gauge.value", at: place["value"])
        let low = number(fields["min"], "gauge.min", at: place["min"])
        let high = number(fields["max"], "gauge.max", at: place["max"])
        digits(fields["digits"], at: place["digits"])
        let bound = binds(fields["bind"], "gauge.bind", at: place["bind"], allowed: PartFace.Gauge.binds, list: false)
        if fields["value"] == nil, !bound.contains("value") { refused(place["value"], "A gauge shows its value or binds it; this one does neither.") }
        if fields["max"] == nil, !bound.contains("max") { refused(place["max"], "A gauge gives its max or binds it, so its range is known.") }
        let floor: Double? = bound.contains("min") ? nil : fields["min"] == nil ? 0 : low
        if let high, let floor, !bound.contains("max"), !bound.contains("min"), high <= floor {
            refused(place["min"], "gauge.min (0 when left out) is not below gauge.max; a range runs from min up to max.")
        }
        let warn = number(fields["warn"], "gauge.warn", at: place["warn"])
        let critical = number(fields["critical"], "gauge.critical", at: place["critical"])
        let target = number(fields["target"], "gauge.target", at: place["target"])
        choice(fields["form"], PartFace.Gauge.forms, "gauge.form is dial, ring or bar.", at: place["form"])
        if let given = fields["zones"] {
            if case .object(let named) = given, !named.isEmpty {
                for (zone, words) in named.sorted(by: { $0.key < $1.key }) {
                    guard PartFace.Gauge.zoneNames.contains(zone) else {
                        refused(place["zones"][zone], "gauge.zones names only normal, warn and critical.")
                        continue
                    }
                    if zone != "normal", fields[zone] == nil {
                        refused(place["zones"][zone], "gauge.zones.\(zone) names a zone the gauge has no \(zone) line for.")
                    }
                    self.words(words, "gauge.zones.\(zone)", at: place["zones"][zone], limit: PartFace.Gauge.zoneLimit)
                }
            } else {
                refused(place["zones"], "gauge.zones is {normal?, warn?, critical?}: the word its state says in each zone.")
            }
        }
        var falls: Bool? = false
        if let given = fields["low_is_bad"] {
            falls = given.boolValue
            if falls == nil {
                refused(place["low_is_bad"], "gauge.low_is_bad is true or false: true when a lower value is worse.")
            } else if fields["warn"] == nil, fields["critical"] == nil {
                refused(place["low_is_bad"], "gauge.low_is_bad turns warn and critical around; give at least one of them.")
            }
        }
        let top: Double? = bound.contains("max") ? nil : high
        for (name, line) in [("warn", warn), ("critical", critical), ("target", target)] {
            guard let line else { continue }
            if let floor, line < floor {
                refused(place[name], "gauge.\(name) lies below its min (0 when left out); a line is drawn within its range.")
            } else if let top, line > top {
                refused(place[name], "gauge.\(name) lies above its max; a line is drawn within its range.")
            }
        }
        if let warn, let critical, let falls, falls ? critical >= warn : critical <= warn {
            refused(place["critical"], "gauge.critical is not past gauge.warn; critical lies "
                + (falls ? "below warn when low_is_bad is true." : "above warn, or below it with low_is_bad:true."))
        }
    }

    func table(_ fields: [String: JSONValue], at place: Path) {
        only(fields, PartFace.StatusTable.fields, "A status table", at: place)
        if let given = fields["columns"] {
            if case .array(let heads) = given, (1...2).contains(heads.count) {
                for (index, head) in heads.enumerated() {
                    words(head, "table.columns[\(index)]", at: place["columns"][index], limit: PartFace.StatusTable.columnLimit)
                }
            } else {
                refused(place["columns"], "table.columns is a list of one or two headers: the label column's, then the value column's.")
            }
        }
        let bound = binds(fields["bind"], "table.bind", at: place["bind"], allowed: PartFace.StatusTable.binds, list: true)
        var rows: [JSONValue] = []
        if let given = fields["rows"] {
            if case .array(let list) = given, list.count <= PartFace.StatusTable.rowLimit { rows = list } else {
                refused(place["rows"], "table.rows is a list of at most \(PartFace.StatusTable.rowLimit) rows.")
            }
        }
        let listed = fields["rows"] != nil
        if !listed, fields["bind"] == nil { refused(place["rows"], "A status table holds rows or binds them; this one does neither.") }
        if listed, fields["bind"] != nil {
            refused(place["bind"], "A status table takes its rows from rows or from one list with bind, not both; a row of its own binds with its own bind.")
        }
        if !bound.isEmpty, !bound.contains("label") { refused(place["bind"]["label"], "table.bind takes each row's label from the list too.") }
        let statuses = PartFace.StatusTable.Status.allCases.map(\.rawValue)
        for (index, entry) in rows.enumerated() {
            let what = "table.rows[\(index)]"
            let at = place["rows"][index]
            guard case .object(let row) = entry else {
                refused(at, "\(what) is an object {label, value?, status?, bind?}.")
                continue
            }
            only(row, PartFace.StatusTable.rowFields, what, at: at)
            PartFace.walkAbout(row["about"], at: at["about"], faults)
            let isPath = { (value: JSONValue?) in value?.stringValue.map(PartFace.StatusTable.isPath) == true }
            words(row["label"], what + ".label", at: at["label"],
                  limit: isPath(row["label"]) ? PartFace.StatusTable.pathLimit : PartFace.StatusTable.wordLimit)
            if isPath(row["value"]) {
                words(row["value"], what + ".value", at: at["value"], limit: PartFace.StatusTable.pathLimit)
            } else {
                figure(row["value"], what + ".value", at: at["value"])
            }
            if let status = row["status"], !statuses.contains(status.stringValue ?? "") {
                refused(at["status"], "\(what).status is calm, trouble or needsYou (only while the row waits on the user).")
            }
            let own = binds(row["bind"], what + ".bind", at: at["bind"], allowed: PartFace.StatusTable.binds, list: false)
            if row["label"] == nil, !own.contains("label"), !bound.contains("label") {
                refused(at["label"], "\(what) names its label or binds it.")
            }
        }
    }

    func timeline(_ fields: [String: JSONValue], at place: Path) {
        only(fields, PartFace.Timeline.fields, "A timeline", at: place)
        let bound = binds(fields["bind"], "timeline.bind", at: place["bind"], allowed: PartFace.Timeline.binds, list: true)
        var events: [JSONValue] = []
        if let given = fields["events"] {
            if case .array(let list) = given, list.count <= PartFace.Timeline.eventLimit { events = list } else {
                refused(place["events"], "timeline.events is a list of at most \(PartFace.Timeline.eventLimit) events.")
            }
        }
        let listed = fields["events"] != nil
        if !listed, fields["bind"] == nil { refused(place["events"], "A timeline holds events or binds them; this one does neither.") }
        if listed, fields["bind"] != nil { refused(place["bind"], "A timeline takes its events from events or from one list with bind, not both.") }
        if !bound.isEmpty, !PartFace.Timeline.needs.isSubset(of: bound) {
            refused(place["bind"][PartFace.Timeline.needs.subtracting(bound).sorted().first ?? "time"],
                    "timeline.bind takes both time and words from the list.")
        }
        var kind: Bool?
        for (index, entry) in events.enumerated() {
            let what = "timeline.events[\(index)]"
            let at = place["events"][index]
            guard case .object(let event) = entry else {
                refused(at, "\(what) is an object {time, words}.")
                continue
            }
            only(event, PartFace.Timeline.eventFields, what, at: at)
            PartFace.walkAbout(event["about"], at: at["about"], faults)
            words(event["time"], what + ".time", at: at["time"], limit: PartFace.Timeline.timeLimit)
            words(event["words"], what + ".words", at: at["words"], limit: PartFace.Timeline.wordLimit)
            words(event["end"], what + ".end", at: at["end"], limit: PartFace.Timeline.timeLimit)
            choice(event["tone"], PartFace.Timeline.tones, what + ".tone is good, warn or bad.", at: at["tone"])
            if let end = event["end"]?.stringValue {
                if let fault = PartFace.Timeline.spanFault(from: event["time"]?.stringValue, to: end, kind: kind) {
                    refused(at["end"], what + ".end: " + fault + "; an end is the same kind as its time, not before it, and every span in one timeline one kind.")
                } else {
                    kind = kind ?? PartFace.Timeline.moment(end)?.clock
                }
            }
            for field in ["time", "words"] where event[field] == nil { refused(at[field], "\(what) gives its \(field).") }
        }
    }
}
