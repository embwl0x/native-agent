import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Packet.swift` | A pane's packet as JSON: setters for its controls and forms that have none, all saved controls applied in one walk of the rows, forms and canvas handles, and the values read as words |

extension ConversationPanes {
    static func keyed(_ packet: JSONValue, action: String, showing: String? = nil) -> JSONValue {
        guard case .object(var fields) = packet, case .object(let face)? = fields["face"],
              fields["keys"] == nil || fields["keys"]?.objectValue != nil else { return packet }
        var keys = fields["keys"]?.objectValue ?? [:]
        func call(_ field: String, _ key: String) -> JSONValue {
            var args = [field: JSONValue.string(key)]
            args["shown"] = showing.map(JSONValue.string)
            return .object(["action": .string(action), "args": .object(args)])
        }
        func entry(_ key: String) -> [String: JSONValue]? {
            guard let held = keys[key] else { return [:] }
            return held.objectValue
        }
        func visit(_ rows: JSONValue?) {
            for row in rows?.arrayValue ?? [] {
                guard let fields = row.objectValue else { continue }
                if fields["control"] != nil, let id = fields["id"]?.stringValue, var key = entry(id), key["set"] == nil {
                    key["set"] = call("pane_row", id)
                    keys[id] = .object(key)
                }
                visit(fields["rows"])
            }
        }
        for item in face["sections"]?.arrayValue ?? [] {
            guard let section = item.objectValue else { continue }
            visit(section["rows"])
            guard let block = section["block"]?.objectValue, block["kind"] == .string("form"), block["protected"] != .bool(true),
                  let key = block["key"]?.stringValue, var held = entry(key),
                  held["submit"] == nil || held["submit"]?.objectValue != nil else { continue }
            var submit = held["submit"]?.objectValue ?? [:]
            for action in block["submit"]?.arrayValue ?? [] {
                guard let id = action.objectValue?["id"]?.stringValue, submit[id] == nil else { continue }
                submit[id] = call("pane_form", key)
            }
            held["submit"] = .object(submit)
            keys[key] = .object(held)
        }
        fields["keys"] = .object(keys)
        return .object(fields)
    }

    static func hasControl(_ id: String, in packet: JSONValue) -> Bool {
        func holds(_ rows: JSONValue?) -> Bool {
            rows?.arrayValue?.contains { item in
                guard let row = item.objectValue else { return false }
                return (row["id"] == .string(id) && row["control"]?.objectValue != nil) || holds(row["rows"])
            } == true
        }
        let sections = packet.objectValue?["face"]?.objectValue?["sections"]?.arrayValue
        return sections?.contains { holds($0.objectValue?["rows"]) } == true
    }

    static func applying(_ controls: [String: JSONValue], to face: JSONValue) -> JSONValue {
        guard !controls.isEmpty, case .object(var fields) = face, case .array(let sections)? = fields["sections"] else { return face }
        var forms = controls.compactMapValues(\.objectValue)
        var was: [String: JSONValue] = [:]
        func set(_ rows: JSONValue) -> JSONValue {
            guard case .array(let list) = rows else { return rows }
            return .array(list.map { (item: JSONValue) -> JSONValue in
                guard case .object(var row) = item else { return item }
                if let id = row["id"]?.stringValue, let value = controls[id], case .object(var control)? = row["control"] {
                    forms[id] = nil
                    if control["on"] != nil { control["on"] = value }
                    else if control["options"] != nil { control["selected"] = value }
                    else if control["text"] != nil { control["text"] = value }
                    else if case .object(var number)? = control["number"] {
                        if was[id] == nil { was[id] = number["value"] }
                        number["value"] = value
                        control["number"] = .object(number)
                    } else if control["date"] != nil { control["date"] = value }
                    row["control"] = .object(control)
                }
                if let nested = row["rows"] { row["rows"] = set(nested) }
                return .object(row)
            })
        }
        let moved = sections.map { (item: JSONValue) -> JSONValue in
            guard case .object(var section) = item, let rows = section["rows"] else { return item }
            section["rows"] = set(rows)
            return .object(section)
        }
        fields["sections"] = .array(was.isEmpty && forms.isEmpty ? moved : moved.map { filled($0, forms: forms, numbers: was) })
        return .object(fields)
    }

    private static func filled(_ section: JSONValue, forms: [String: [String: JSONValue]], numbers: [String: JSONValue]) -> JSONValue {
        func items(_ given: JSONValue?) -> JSONValue? {
            given?.arrayValue.map { list in
                .array(list.map { (entry: JSONValue) -> JSONValue in
                    guard case .object(var item) = entry else { return entry }
                    if let nested = items(item["items"]) { item["items"] = nested }
                    if case .object(var handle)? = item["handle"], handle["drawn"] == nil,
                       let id = handle["control"]?.stringValue, let value = numbers[id] {
                        handle["drawn"] = value
                        item["handle"] = .object(handle)
                    }
                    return .object(item)
                })
            }
        }
        guard case .object(var fields) = section, case .object(var block)? = fields["block"] else { return section }
        if !numbers.isEmpty, case .object(var canvas)? = block["canvas"], let drawn = items(canvas["items"]) {
            canvas["items"] = drawn
            block["canvas"] = .object(canvas)
        }
        if let key = block["key"]?.stringValue, let values = forms[key], case .array(let list)? = block["fields"] {
            block["fields"] = .array(list.map { (entry: JSONValue) -> JSONValue in
                guard case .object(var field) = entry, let id = field["id"]?.stringValue, let value = values[id] else { return entry }
                field["value"] = value
                return .object(field)
            })
        }
        fields["block"] = .object(block)
        return .object(fields)
    }

    static func readings(_ face: PartFace) -> [String] {
        face.sections.flatMap { section -> [String] in
            let rows = section.allRows.compactMap { row in row.control.map { row.title + ": " + reading($0) } }
            guard let block = section.block, block.kind == "form" else { return rows }
            return rows + (block.fields ?? []).filter { $0.kind != "secret" }.map { $0.label + ": " + reading($0) }
        }
    }

    private static func reading(_ control: PartFace.Control) -> String {
        if let on = control.on { return on ? "on" : "off" }
        if let options = control.options {
            return options.first { $0.id == control.selected }?.label ?? control.selected ?? "none chosen"
        }
        if let text = control.text { return text.isEmpty ? "empty" : text }
        if let number = control.number { return amount(number.value) }
        return control.date ?? "none"
    }

    private static func reading(_ field: PartFace.FormField) -> String {
        switch field.value {
        case .string(let text)?:
            if field.kind == "choice" { return field.options?.first { $0.id == text }?.label ?? text }
            return text.isEmpty ? "empty" : text
        case .bool(let on)?: return on ? "on" : "off"
        case .int(let whole)?: return String(whole)
        case .double(let value)?: return amount(value)
        case nil, .null?: return "empty"
        default: return "set"
        }
    }

    static func amount(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e15 ? String(Int64(value)) : String(value)
    }
}
