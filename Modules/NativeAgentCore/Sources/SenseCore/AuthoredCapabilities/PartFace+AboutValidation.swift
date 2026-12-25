import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFace+AboutValidation.swift` | What a face says of pointing and moving, checked: an `about` name (one short line, or a chart series' map of names to its x values), a canvas mark's handle (a line between two ends or a turn between two angles, each end a value), and, over the whole face, that each handle names one row whose control is a number that can move and asks nothing first, that each row shown only by its marks has one that moves it, and, once its calls are bound, that the control is the pane's own to set |

extension PartFace {
    static let handleShape = "A handle is {control:<the id of a row whose control is a number with min and max>, from:{x, y, value}, to:{x, y, value}}: "
        + "the mark slides between the two, setting that control; or, for a dial, {control, turn:{cx, cy, from, to}, values:[a, b]}: it "
        + "turns about cx, cy from one angle in degrees to the other."

    static func walkAbout(_ value: JSONValue?, at path: Path, _ faults: Faults) {
        guard let value else { return }
        if value.stringValue.map({ About.name($0) == $0 }) != true {
            faults.add(path, "about is one short name of at most \(About.limit) characters with no parentheses, such as spike: everything sharing "
                + "it stands out when the user points at any of it.")
        }
    }

    static func walkSeriesAbout(_ value: JSONValue?, points: JSONValue?, at path: Path, _ faults: Faults) {
        guard case .object(let named)? = value else { return walkAbout(value, at: path, faults) }
        let xs = points?.arrayValue.map { $0.compactMap { $0.arrayValue?.first } }
        if named.isEmpty { faults.add(path, "about is one name for the series, or {<name>: <the x of its point>}.") }
        for (name, x) in named.sorted(by: { $0.key < $1.key }) {
            walkAbout(.string(name), at: path[name], faults)
            if let xs, !xs.contains(where: { $0 == x || canvasNumber($0).map { $0 == canvasNumber(x) } == true }) {
                faults.add(path[name], "is no x of this series' points.")
            } else if x.stringValue == nil, canvasNumber(x) == nil {
                faults.add(path[name], "is an x: a finite number or a label.")
            }
        }
    }

    static func walkHandle(_ value: JSONValue?, at path: Path, _ faults: Faults) {
        guard let value else { return }
        func bad(_ place: Path, _ words: String) { faults.add(place, words, teach: handleShape) }
        guard case .object(let fields) = value else { return bad(path, "is no object.") }
        for stray in Set(fields.keys).subtracting(Handle.fields).sorted() { bad(path[stray], "is not a field of a handle.") }
        if fields["control"]?.stringValue?.isEmpty != false { bad(path["control"], "names the row whose control it moves.") }
        func numbers(_ field: String, _ keys: [String]) -> [Double]? {
            let given = fields[field]?.objectValue ?? [:]
            let read = keys.compactMap { canvasNumber(given[$0]) }
            guard Set(given.keys) == Set(keys), read.count == keys.count else {
                bad(path[field], "is {" + keys.joined(separator: ", ") + "}, each a finite number.")
                return nil
            }
            return read
        }
        if fields["drawn"] != nil, canvasNumber(fields["drawn"]) == nil { bad(path["drawn"], "is the value the mark is drawn at, when that is not the control's own.") }
        if fields["turn"] != nil {
            for other in ["from", "to"] where fields[other] != nil { bad(path[other], "belongs to a handle on a line; a dial has turn and values.") }
            if let turn = numbers("turn", ["cx", "cy", "from", "to"]), turn[2] == turn[3] || abs(turn[3] - turn[2]) > 360 {
                bad(path["turn"], "turns between two different angles at most 360 degrees apart.")
            }
            let ends = (fields["values"]?.arrayValue ?? []).compactMap { canvasNumber($0) }
            if fields["values"]?.arrayValue?.count != 2 || ends.count != 2 || ends[0] == ends[1] {
                bad(path["values"], "is [the value at from, the value at to], two different numbers.")
            }
        } else {
            if fields["values"] != nil { bad(path["values"], "belongs to a dial's turn.") }
            if let from = numbers("from", ["x", "y", "value"]), let to = numbers("to", ["x", "y", "value"]) {
                if from[0] == to[0], from[1] == to[1] { bad(path["to"], "is another place than from.") }
                if from[2] == to[2] { bad(path["to"]["value"], "is another value than from's.") }
            }
        }
    }

    static func walkGrips(_ sections: [JSONValue], at path: Path, _ faults: Faults) {
        var controls: [String: [JSONValue]] = [:]
        var bare: [(String, Path)] = []
        func rows(_ value: JSONValue?, at path: Path) {
            for (index, row) in (value?.arrayValue ?? []).enumerated() {
                guard let fields = row.objectValue, let id = fields["id"]?.stringValue else { continue }
                controls[id, default: []].append(fields["control"] ?? .null)
                if fields["onlyMarks"]?.boolValue == true { bare.append((id, path[index]["onlyMarks"])) }
                rows(fields["rows"], at: path[index]["rows"])
            }
        }
        for (index, section) in sections.enumerated() { rows(section.objectValue?["rows"], at: path[index]["rows"]) }

        func still(_ id: String) -> String? {
            guard let held = controls[id] else { return "names \(id), and no row of this face has that id." }
            guard held.count == 1, let control = held.first else { return "names \(id), which is the id of \(held.count) rows; a handle moves the control of one." }
            guard let given = control.objectValue, let number = given["number"]?.objectValue else {
                return "names \(id), " + (control == .null ? "a row with no control." : "whose control takes no number.")
            }
            if given["confirm"]?.stringValue?.isEmpty == false { return "names \(id), whose control asks the user to confirm; a hand on a mark cannot stop to ask." }
            guard let low = canvasNumber(number["min"]), let high = canvasNumber(number["max"]), low < high else {
                return "names \(id), whose number has no min below its max to move between."
            }
            guard Control.Number(value: low, min: low, max: high, step: canvasNumber(number["step"])).moves else {
                return "names \(id), whose step is longer than the way from its min to its max, so it could never move."
            }
            return nil
        }

        var moved: Set<String> = []
        func items(_ value: JSONValue?, at path: Path) {
            for (index, item) in (value?.arrayValue ?? []).enumerated() {
                guard let fields = item.objectValue else { continue }
                items(fields["items"], at: path[index]["items"])
                guard let id = fields["handle"]?.objectValue?["control"]?.stringValue, !id.isEmpty else { continue }
                if let why = still(id) { faults.add(path[index]["handle"]["control"], why, teach: handleShape) } else { moved.insert(id) }
            }
        }
        for (index, section) in sections.enumerated() {
            let block = section.objectValue?["block"]?.objectValue
            items(block?["canvas"]?.objectValue?["items"], at: path[index]["block"]["canvas"]["items"])
            let marks = block?["chart"]?.objectValue?["marks"]?.arrayValue ?? []
            for (offset, mark) in marks.enumerated() {
                guard let id = mark.objectValue?["control"]?.stringValue else { continue }
                if let why = still(id) { faults.add(path[index]["block"]["chart"]["marks"][offset]["control"], why) }
                else { moved.insert(id) }
            }
        }
        for (id, place) in bare where !moved.contains(id) {
            faults.add(place, "leaves \(id) to the marks that move it, and no mark's handle can, so nothing would show it.", teach: handleShape)
        }
    }

    func checkingGrips() throws -> PartFace {
        let controls = Dictionary(allRows.compactMap { row in row.control.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        for section in sections {
            guard let block = section.block else { continue }
            let canvas = (block.canvas?.flat ?? []).compactMap { $0.handle?.control }
            let rules = (block.chart?.references ?? []).compactMap(\.control)
            for id in canvas + rules {
                guard let call = controls[id]?.call else {
                    throw PartCallError(code: "bad_face", message: "In \(block.key), a mark's handle names \(id), a row nothing sets here, so the mark could not move it.")
                }
                guard call.sets(row: id) else {
                    throw PartCallError(code: "bad_face", message: "In \(block.key), a mark's handle names \(id), which keys.\(id).set gives to "
                        + "\(call.action). A mark moves only a control the pane itself holds: leave keys.\(id).set out, or take the handle off.")
                }
            }
        }
        return self
    }
}
