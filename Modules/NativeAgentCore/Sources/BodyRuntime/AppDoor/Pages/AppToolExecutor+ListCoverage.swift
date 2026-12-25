import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+ListCoverage.swift` | Whether an answer reads on past what it carries, which markers belong to one list, whether a deed is final, and an action's one-per-value argument |

extension AppToolExecutor {
    static func doorFinal(_ payload: JSONValue) -> Bool {
        guard case .object(var run) = payload else { return false }
        if run["irreversible"] == .bool(true) { return true }
        while run["calls"] == nil, let nested = run["result"]?.objectValue { run = nested }
        guard case .array(let calls)? = run["calls"] else { return false }
        return calls.contains { $0.objectValue?["irreversible"] == .bool(true) }
    }

    static let doorTotals = ["total", "total_size", "matched_count", "matching_sections", "matching_total"]
    static let doorOnward = ["next_offset", "next_cursor", "nextCursor", "next_page", "next_page_token", "nextPageToken", "next_after_id",
                             "continuation", "source_continues"]
    static let doorPaging = ["has_more", "truncated", "more_matches_in_page", "at_limit", "limit_reached", "omitted", "offset", "page_count",
                             "pages_read", "limit", "row_cap"] + doorOnward
    static let doorWhole = ["partial", "reply_truncated", "total_is_complete", "source_continues", "full_result_retained", "omitted_bytes"]

    static func doorListMarkers(_ name: String) -> [String] {
        [name + "_has_more", "has_more_" + name, name + "_next_offset", "next_" + name + "_offset", "next_" + name, name + "_total",
         "total_" + name, name + "_count", name + "_offset", name + "_omitted", "additional_" + name, name + "_truncated", name + "Truncated"]
    }

    static func doorCarried(_ fields: [String: JSONValue], for name: String, leaf: Bool) -> [String: JSONValue] {
        var kept = fields.filter { doorWhole.contains($0.key) }
        if let status = fields["status"], ["partial", "incomplete"].contains(status.stringValue ?? "") { kept["status"] = status }
        if let said = fields["coverage"]?.objectValue?.filter({ ["complete_in_declared_scope", "complete"].contains($0.key) }), !said.isEmpty {
            kept["coverage"] = .object(said)
        }
        if doorShortfall(fields) { kept["partial"] = .bool(true) }
        let lists = doorLists(fields)
        if leaf || lists[name] != nil {
            for marker in doorPaging + doorListMarkers(name) + ["page", "start", "skip"] { kept[marker] = fields[marker] }
            for (field, value) in fields where field.hasPrefix("older_before_") { kept[field] = value }
            if lists.count <= 1 || lists[name] == nil {
                for total in doorTotals + ["unit"] { kept[total] = fields[total] }
            } else if let list = lists[name], fields["unit"] == nil, !doorListMarkers(name).contains(where: { fields[$0] != nil }),
                      doorTotals.contains(where: { (fields[$0]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0) > Double(list.count) }) {
                kept[name + "_has_more"] = .bool(true)
            }
        }
        func number(_ value: JSONValue?) -> Bool {
            switch value {
            case .int?, .double?: true
            default: false
            }
        }
        if leaf && number(fields[name]) || kept.values.contains(where: { number($0) }), doorReadsOn(fields) == true {
            kept["partial"] = .bool(true)
        }
        return kept
    }

    static func doorNamedList(_ field: String) -> String? {
        for suffix in ["_has_more", "_omitted", "_truncated", "Truncated"] where field.hasSuffix(suffix) && field.count > suffix.count {
            return String(field.dropLast(suffix.count))
        }
        for prefix in ["has_more_", "additional_"] where field.hasPrefix(prefix) && field.count > prefix.count {
            return String(field.dropFirst(prefix.count))
        }
        return nil
    }

    private static func doorLists(_ fields: [String: JSONValue]) -> [String: [JSONValue]] {
        var lists = fields.compactMapValues(\.arrayValue)
        lists["argument_notes"] = nil
        return lists
    }

    private static func doorShortfall(_ fields: [String: JSONValue]) -> Bool {
        if fields["reading_complete"] == .bool(false) || fields["coverage"] == .string("partial") || fields["coverage"] == .string("incomplete") { return true }
        guard let count = fields["count"]?.exactIntegerValue, let shown = fields["shown"]?.exactIntegerValue else { return false }
        return shown < count
    }

    static func doorIncomplete(_ fields: [String: JSONValue]) -> Bool {
        let coverage = fields["coverage"]?.objectValue
        let status = fields["status"]?.stringValue
        return doorShortfall(fields) || fields["partial"] == .bool(true) || status == "partial" || status == "incomplete" || fields["reply_truncated"] == .bool(true)
            || fields["total_is_complete"] == .bool(false) || (fields["source_continues"] ?? .null) != .null
            || fields["full_result_retained"] == .bool(false)
            || (fields["omitted_bytes"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0) > 0
            || (coverage?["complete_in_declared_scope"] ?? coverage?["complete"]) == .bool(false)
    }

    static func doorReadsOn(_ fields: [String: JSONValue]) -> Bool? {
        if doorIncomplete(fields) { return true }
        func given(_ name: String) -> Bool {
            switch fields[name] {
            case nil, .null?: false
            case .string(let text)?: !text.isEmpty
            default: true
            }
        }
        func number(_ name: String) -> Double? { fields[name]?.numberValue(coercingStrings: false, finiteOnly: true) }
        func more(_ name: String) -> Bool {
            switch fields[name] {
            case .bool(let truth)?: truth
            case .array(let items)?: !items.isEmpty
            default: (number(name) ?? 0) > 0
            }
        }
        let lists = doorLists(fields)
        func own(_ name: String, _ list: [JSONValue]) -> Bool {
            [name + "_has_more", "has_more_" + name].contains { fields[$0] == .bool(true) }
                || [name + "_next_offset", "next_" + name + "_offset", "next_" + name].contains(where: given) || (number(name + "_offset") ?? 0) > 0
                || [name + "_omitted", "additional_" + name, name + "_truncated", name + "Truncated"].contains(where: more)
                || [name + "_total", "total_" + name, name + "_count"].contains { total in
                    fields[total].map { !doorSameNumber($0, .int(Int64(list.count))) } ?? false
                }
        }
        if lists.contains(where: { own($0.key, $0.value) }) { return true }
        let strays = fields.keys.filter { name in
            guard let named = doorNamedList(name) else { return false }
            return fields[named].map { $0.arrayValue != nil } ?? true
        }
        let holds = !lists.isEmpty
        let older = fields.keys.filter { $0.hasPrefix("older_before_") }
        if strays.contains(where: more) || (number("offset") ?? 0) > 0 || holds && ((number("start") ?? 0) > 0 || (number("skip") ?? 0) > 0)
            || (number("page") ?? 0) > 0 || fields["has_more"] == .bool(true) || more("truncated") || (number("omitted") ?? 0) > 0
            || ["more_matches_in_page", "at_limit", "limit_reached"].contains(where: { fields[$0] == .bool(true) })
            || doorOnward.contains(where: given) || older.contains(where: given) { return true }
        if let pages = number("page_count"), let page = number("page"), page + max(1, number("pages_read") ?? 1) < pages { return true }
        if lists.count == 1, fields["unit"] == nil, let list = lists.first?.value {
            if doorTotals.contains(where: { (number($0) ?? 0) > Double(list.count) }) { return true }
            if let total = fields["total"] ?? fields["total_size"], doorSameNumber(total, .int(Int64(list.count))) { return false }
            if fields["has_more"] == nil, !list.isEmpty, [number("limit"), number("row_cap")].contains(Double(list.count)) { return true }
        }
        let spoke = !strays.isEmpty || !older.isEmpty || fields["coverage"]?.objectValue != nil || number("page") != nil
            || (doorWhole + doorTotals + doorPaging).contains { fields[$0] != nil } || holds && (fields["start"] != nil || fields["skip"] != nil)
        return spoke ? false : nil
    }

    static func doorSameNumber(_ number: JSONValue, _ value: JSONValue) -> Bool {
        if case .int(let said) = number, case .int(let came) = value { return said == came }
        guard let said = number.numberValue(coercingStrings: false, finiteOnly: true) else { return false }
        return value.numberValue(coercingStrings: false, finiteOnly: true) == said
    }

    static func doorPlural(_ action: AppAction, _ args: [String: JSONValue], schema: JSONValue) -> (String, [JSONValue])? {
        guard let (key, values) = doorPlural(action, args.mapValues(OwnedProgram.Calls.Argument.value), schema: schema) else { return nil }
        return (key, values.compactMap(\.value))
    }

    static func doorPlural(_ action: AppAction, _ args: [String: OwnedProgram.Calls.Argument], schema: JSONValue)
        -> (String, [OwnedProgram.Calls.Argument])? {
        typealias Argument = OwnedProgram.Calls.Argument
        guard let properties = schema.objectValue?["properties"]?.objectValue else { return nil }
        let eligible = AppActions.pluralKeys(action, properties: properties)
        let plural = args.compactMap { key, value -> (String, [Argument])? in
            let values: [Argument]?
            if case .array(let elements) = value { values = elements }
            else { values = value.value?.arrayValue?.map(Argument.value) }
            guard eligible.contains(key), let values, !values.isEmpty,
                  let property = properties[key], value.problem(schema: property, path: key) != nil,
                  values.allSatisfy({ element in
                      switch element {
                      case .array, .object: return false
                      case .unknown: return true
                      case .value(let value):
                          if case .array = value { return false }
                          if case .object = value { return false }
                          return true
                      }
                  })
            else { return nil }
            return (key, values)
        }
        return plural.count == 1 ? plural[0] : nil
    }
}
