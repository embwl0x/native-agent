import Foundation
// Blueprint: | `PartFace+Tabled.swift` | A drawn face read as rows, in the order it draws them (`tabled`): everything it names with what it says beside it, whichever part of the face says it, each chart's points rows of its own with a column for each series, a control or a series that only says amounts already named adding none, and the sections named when more than one holds rows |

extension PartFace {
    public var tabled: [BoardDocument.Element] {
        var rows: [BoardDocument.Element] = []
        for section in sections {
            let earlier = rows.count
            func told(_ name: String?, _ value: Value?, in series: String? = nil) -> Bool {
                guard let amount = value?.amount, let name, !name.isEmpty else { return false }
                return rows[..<earlier].contains { row in
                    guard row.string("title") == name else { return false }
                    if let series, row.fields["cells"]?.members?[series]?.doubleValue == amount.size { return true }
                    return row.fields["value"]?.amount.map { $0.size == amount.size && ($0.unit == amount.unit || $0.unit == nil || amount.unit == nil) } == true
                }
            }
            func add(_ name: String?, _ value: Value?, _ notes: [String?] = [], id: String = "", cells: [String: Value] = [:]) {
                let note = notes.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
                var fields: [String: Value] = ["id": .string(id), "type": .string("row"), "title": .string(name ?? "")]
                fields["value"] = value
                fields["detail"] = note.isEmpty ? nil : .string(note)
                fields["section"] = section.title.flatMap { $0.isEmpty ? nil : Value.string($0) }
                fields["cells"] = cells.isEmpty ? nil : .object(cells)
                rows.append(.init(fields))
            }
            guard let block = section.block else {
                for row in section.allRows where row.control == nil || row.at != nil || row.detail != nil || !told(row.title, row.said) {
                    add(row.title, row.said, [row.at, row.detail], id: row.id)
                }
                continue
            }
            for row in block.table?.rows ?? [] { add(row.label, row.value, [row.status?.title]) }
            if let stat = block.stat { add(stat.label, stat.value, [stat.unit, stat.change]) }
            if let gauge = block.gauge { add(gauge.label, gauge.value.map(Value.double), [gauge.unit]) }
            for event in block.timeline?.events ?? [] { add(event.words, event.time.map(Value.string), [event.end]) }
            for field in block.fields ?? [] where field.kind != "secret" { add(field.label, field.value) }
            var places: [String: [Int]] = [:]
            var used: [String: [String: Int]] = [:]
            for series in block.chart?.series ?? [] where !series.points.allSatisfy({ told($0.x.words, .double($0.y), in: series.name) }) {
                for point in series.points {
                    let name = point.x.words
                    let index = used[series.name]?[name] ?? 0
                    used[series.name, default: [:]][name] = index + 1
                    if let matches = places[name], index < matches.count {
                        let at = matches[index]
                        rows[at].fields["cells"] = .object((rows[at].fields["cells"]?.members ?? [:]).merging([series.name: .double(point.y)]) { $1 })
                    } else {
                        places[name, default: []].append(rows.count)
                        add(name, nil, cells: [series.name: .double(point.y)])
                    }
                }
            }
        }
        if Set(rows.map { $0.string("section") }).count < 2 { for at in rows.indices { rows[at].fields["section"] = nil } }
        return rows
    }
}

private extension PartFace.Row {
    var said: PartFace.Value? {
        if let value { return .string(value) }
        guard let control else { return meter.map { .double($0.value) } }
        if let on = control.on { return .string(on ? "Yes" : "No") }
        if let options = control.options { return options.first { $0.id == control.selected }.map { .string($0.label) } }
        return control.number.map { .double($0.value) } ?? (control.text ?? control.date).map(PartFace.Value.string)
    }
}

private extension PartFace.Value {
    var amount: (size: Double, unit: TableUnit?)? {
        guard let words = stringValue else { return doubleValue.map { ($0, nil) } }
        if let bare = Double(words) { return (bare, nil) }
        guard case .amounts(let sizes, let unit)? = TableAmount.column([words], blanks: [false], under: ""), let size = sizes.first ?? nil else { return nil }
        return (size, unit)
    }
}
