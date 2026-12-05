import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `AppToolExecutor+BatchValues.swift` | Returned-value binding, checks and closing words |

extension AppToolExecutor {
    static func doorCarriesFound(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields):
            if doorReference(fields) != nil { return true }
            return fields.values.contains { doorCarriesFound($0) }
        case .array(let items): return items.contains { doorCarriesFound($0) }
        default: return false
        }
    }

    /// A value taken from an earlier step: {found: path} takes what is at the path; {only: path} also needs each list the path passes
    /// through by name, and the one it ends on, to hold exactly one.
    static func doorReference(_ fields: [String: JSONValue]) -> (path: String, only: Bool)? {
        guard fields.count == 1 else { return nil }
        if let path = fields["found"]?.stringValue { return (path, false) }
        return fields["only"]?.stringValue.map { ($0, true) }
    }

    typealias DoorMiss = (place: String, expected: JSONValue, found: JSONValue?)
    struct DoorUnfound: Error {
        let reference: String
        let why: String
        var notOne = false
    }

    static func doorBound(_ input: [String: JSONValue], came: [Int: JSONValue], names: [String: Int],
                                  previewed: Set<Int>, before step: Int, used: (Int) -> Void) throws -> [String: JSONValue] {
        var call = input
        if let args = call["args"] { call["args"] = try doorFound(args, came: came, names: names, previewed: previewed, before: step, used: used) }
        for key in ToolNameAliases.batchTextKeys {
            guard let value = call[key], let fields = value.objectValue, let reference = doorReference(fields) else { continue }
            let bound = try doorFound(value, came: came, names: names, previewed: previewed, before: step, used: used)
            guard bound.trimmedString != nil else { throw DoorUnfound(reference: reference.path, why: "it is \(doorShown(bound)), not one line of text") }
            call[key] = bound
        }
        return call
    }

    static func doorFound(_ value: JSONValue, came: [Int: JSONValue], names: [String: Int], previewed: Set<Int>,
                          before step: Int, used: (Int) -> Void) throws -> JSONValue {
        switch value {
        case .object(let fields):
            guard let (reference, only) = doorReference(fields) else {
                return .object(try fields.mapValues { try doorFound($0, came: came, names: names, previewed: previewed, before: step, used: used) })
            }
            let segments = reference.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let head = segments[0]
            guard let source = names[head] ?? Int(head), (1..<step).contains(source) else {
                throw DoorUnfound(reference: reference, why: "no step \(head) comes before this one")
            }
            guard var place = came[source] else {
                throw DoorUnfound(reference: reference, why: previewed.contains(source)
                    ? "step \(source) was only previewed, so nothing came back from it"
                    : "step \(source) did not run or did not land, so nothing came back from it")
            }
            var reached = head
            func sole(_ place: JSONValue) throws -> JSONValue {
                guard only, case .array(let items) = place else { return place }
                guard items.count == 1 else {
                    throw DoorUnfound(reference: reference, why: "\(reached) holds \(items.count)", notOne: true)
                }
                return items[0]
            }
            for segment in segments.dropFirst() {
                if Int(segment) == nil { place = try sole(place) }
                let next: JSONValue? = switch place {
                case .object(let fields): fields[segment]
                case .array(let items): Int(segment).flatMap { items.indices.contains($0) ? items[$0] : nil }
                default: nil
                }
                guard let next else {
                    let there: String = switch place {
                    case .object(let fields): fields.isEmpty ? "it has no keys" : "its keys are " + fields.keys.sorted().prefix(30).joined(separator: ", ")
                    case .array(let items): "it is a list of \(items.count)"
                    default: "it is \(doorShown(place))"
                    }
                    throw DoorUnfound(reference: reference, why: "\(reached) has no \(segment); \(there)")
                }
                place = next
                reached += "." + segment
            }
            let bound = try sole(place)
            used(source)
            return bound
        case .array(let items):
            return .array(try items.map { try doorFound($0, came: came, names: names, previewed: previewed, before: step, used: used) })
        default:
            return value
        }
    }

    static func doorFinal(_ payload: JSONValue) -> Bool {
        guard case .object(var run) = payload else { return false }
        if run["irreversible"] == .bool(true) { return true }
        while run["calls"] == nil, let nested = run["result"]?.objectValue { run = nested }
        guard case .array(let calls)? = run["calls"] else { return false }
        return calls.contains { $0.objectValue?["irreversible"] == .bool(true) }
    }

    static func doorFilled(_ words: String, _ filled: [String: String]) -> String {
        var said = "", rest = Substring(words)
        while let open = rest.firstIndex(of: "{") {
            said += String(rest[..<open])
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "}"), let value = filled[String(after[..<close])] {
                said += value
                rest = after[after.index(after: close)...]
            } else {
                said += "{"
                rest = after
            }
        }
        return said + String(rest)
    }

    static func doorMisses(_ pattern: JSONValue, _ value: JSONValue?, at place: String, said: Set<String> = []) -> [DoorMiss] {
        let miss: [DoorMiss] = [(place, pattern, value)]
        switch pattern {
        case .null:
            return doorAbsent(value) ? [] : miss
        case .string("any"):
            return []
        case .string("non-empty"):
            return doorAbsent(value) ? miss : []
        case .object(let shape) where shape.count == 1 && (shape["any"] != nil || shape["non-empty"] != nil):
            return shape["any"] != nil || !doorAbsent(value) ? [] : miss
        case .string(let text) where place == "result":
            // Bare text over the whole result is looked for in what the action returned, never in the receipt's bookkeeping or the agent's own words.
            let returned = value.map(doorReturned)
            return text.isEmpty || returned.map { doorHolds($0, text, said: said) } == true ? [] : [(place, pattern, returned)]
        case .string(let text):
            return text.isEmpty || value.map { doorHolds($0, text, said: []) } == true ? [] : miss
        case .int, .double:
            return doorSameNumber(pattern, value, strings: true) ? [] : miss
        case .bool(let truth):
            return value == .bool(truth) || value?.stringValue?.lowercased() == (truth ? "true" : "false") ? [] : miss
        case .object(let shape) where shape.count == 1 && shape["exactly"] != nil:
            let whole = shape["exactly"] ?? .null
            let given = value ?? .null
            return given == whole || doorSameNumber(whole, given, strings: false) ? [] : miss
        case .object(let shape) where shape.count == 1 && shape["not"] != nil:
            return doorMisses(shape["not"] ?? .null, value, at: place, said: said).isEmpty ? miss : []
        case .object(let shape):
            if shape.count == 1, let said = shape["count"], case .int = said, let length = doorSoleList(value)?.count {
                return said == .int(Int64(length)) ? [] : [(place, pattern, .int(Int64(length)))]
            }
            guard case .object(let fields)? = value else { return miss }
            return shape.keys.sorted().flatMap { key in
                doorMisses(shape[key] ?? .null, fields[key], at: place == "result" ? key : place + "." + key)
            }
        case .array(let shapes):
            guard case .array(let items)? = value else { return miss }
            return shapes.compactMap { shape -> DoorMiss? in
                items.contains { doorMisses(shape, $0, at: place, said: said).isEmpty } ? nil : (place, shape, value)
            }
        }
    }

    /// Some text or scalar anywhere in the value contains the text, whatever the case. Field names are not text that came back, and neither is a
    /// value that is only one of the step's own arguments said back.
    static func doorHolds(_ value: JSONValue, _ text: String, said: Set<String>) -> Bool {
        switch value {
        case .object(let fields): fields.values.contains { doorHolds($0, text, said: said) }
        case .array(let items): items.contains { doorHolds($0, text, said: said) }
        default: value.scalarText.map { !said.contains($0) && $0.localizedCaseInsensitiveContains(text) } == true
        }
    }

    static func doorSoleList(_ value: JSONValue?) -> [JSONValue]? {
        if case .array(let items)? = value { return items }
        guard case .object(let fields)? = value, fields["count"] == nil else { return nil }
        let lists = fields.filter { $0.key != "argument_notes" }.values.compactMap(\.arrayValue)
        return lists.count == 1 ? lists[0] : nil
    }

    static func doorReturned(_ value: JSONValue) -> JSONValue {
        guard case .object(let fields) = value else { return value }
        return .object(fields.filter { $0.key == "result" || !ToolResult.formEnvelope.contains($0.key) })
    }

    static func doorSaid(_ value: JSONValue?) -> Set<String> {
        switch value {
        case .object(let fields)?: fields.values.reduce(into: Set<String>()) { $0.formUnion(doorSaid($1)) }
        case .array(let items)?: items.reduce(into: Set<String>()) { $0.formUnion(doorSaid($1)) }
        default: Set([value?.scalarText].compactMap { $0 })
        }
    }

    /// The same number: whole numbers as whole numbers, so two that differ past a double's reach stay different.
    static func doorSameNumber(_ number: JSONValue, _ value: JSONValue?, strings: Bool) -> Bool {
        if case .int(let said) = number {
            if case .int(let came)? = value { return said == came }
            if strings, case .string(let text)? = value, let came = Int64(text) { return said == came }
        }
        guard let said = number.numberValue(coercingStrings: false, finiteOnly: true) else { return false }
        return value?.numberValue(coercingStrings: strings, finiteOnly: true) == said
    }

    static func doorAbsent(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .null?: true
        case .string(let text)?: text.isEmpty
        case .array(let items)?: items.isEmpty
        case .object(let fields)?: fields.isEmpty
        default: false
        }
    }

    static func doorShown(_ value: JSONValue) -> String {
        let text = (try? value.serialize(pretty: false)) ?? "an unprintable value"
        return text.count > 300 ? String(text.prefix(300)) + "…" : text
    }

    static func doorBounded(_ value: JSONValue?) -> JSONValue {
        guard let value else { return .null }
        return ((try? value.serialize(pretty: false))?.count ?? 0) > 300 ? .string(doorShown(value)) : value
    }

    /// The one argument given a list where the action takes a single value, and its values; nil when there is none, or more than one. A key or token never fans
    /// out.
    static func doorPlural(_ action: AppAction, _ args: [String: JSONValue], discovery: [String: JSONValue]) -> (String, [JSONValue])? {
        guard let (key, values) = doorPlural(action, args.mapValues(OwnedProgram.Calls.Argument.value), discovery: discovery) else { return nil }
        return (key, values.compactMap(\.value))
    }

    static func doorPlural(_ action: AppAction, _ args: [String: OwnedProgram.Calls.Argument], discovery: [String: JSONValue]) -> (String, [OwnedProgram.Calls
        .Argument])? {
        typealias Argument = OwnedProgram.Calls.Argument
        guard let properties = discovery["args_schema"]?.objectValue?["properties"]?.objectValue else { return nil }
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
