import SenseCore
import MacNerves
import Foundation
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
import DeskCore
// Blueprint: | `AppToolExecutor+BatchValues.swift` | Returned-value binding, checks and closing words: one judge for a batch's and a script's `then_say` and for the words a script returns as `say` |

extension AppToolExecutor {
    struct DoorClosingProof {
        var previewed: Bool
        var settled: Bool
        var unproven: String?
        var permanent: String?
        var onlyRead: Bool
        var came: [Int: JSONValue]
        var names: [String: Int]
        var previewedSteps: Set<Int> = []
        var steps: Int
        var own = false
    }

    static func doorClosingSlots(_ base: [String: JSONValue], from source: String) -> [String: JSONValue] {
        guard case .string(let words)? = base["then_say"] else { return base }
        var base = base
        var slots = base["with"]?.objectValue ?? [:]
        for name in doorClosingNames(words) where slots[name] == nil {
            slots[name] = .object(["found": .string(source + "." + name)])
        }
        if !slots.isEmpty { base["with"] = .object(slots) }
        return base
    }

    static func doorClosingNames(_ words: String) -> [String] {
        words.matches(of: /\{([A-Za-z_][A-Za-z0-9_]*)\}/).map { String($0.1) }
    }

    static func doorClosingMalformed(_ base: [String: JSONValue], reason: String, infers: Bool,
                                     knows: (String) -> Bool) -> JSONValue? {
        if let words = base["then_say"], (words.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return doorRefusal(reason,
                "then_say is the words to say when the deed comes back as said: text, not empty. Nothing was run.",
                remedy: "correct_arguments", "Give then_say as text, then call again.")
        }
        if let slots = base["with"] {
            guard base["then_say"] != nil, case .object(let fields) = slots,
                  fields.values.allSatisfy({ $0.objectValue.flatMap(doorReference) != nil }) else {
                return doorRefusal(reason,
                    "with fills the slots of then_say, beside it: an object whose every value is {found: \"<step>.<path>\"} or {only: \"<step>.<list>.<field>\"}"
                    + " (beside a script, the step is the number of the call it made, counting from 1). Nothing was run.",
                    remedy: "correct_arguments", "Give then_say with it, and each slot as {found: \"<step>.<path>\"}, then call again.")
            }
            for (name, slot) in fields.sorted(by: { $0.key < $1.key }) {
                guard let path = slot.objectValue.flatMap(doorReference)?.path,
                      let head = path.split(separator: ".", omittingEmptySubsequences: false).first.map(String.init), !knows(head) else { continue }
                return doorRefusal(reason,
                    "with's slot \(name) reads \(path), and nothing named \(head) comes back from this call: a slot names a step by its number "
                    + "or its as, and beside a script the number of the call it made, counting from 1. Nothing was run.",
                    remedy: "correct_arguments", "Point \(name) at a step or call that comes back, then call again.")
            }
        }
        if !infers, case .string(let words)? = base["then_say"] {
            let filled = Set(base["with"]?.objectValue?.keys.map { $0 } ?? [])
            if let open = doorClosingNames(words).first(where: { !filled.contains($0) }) {
                return doorRefusal(reason, "then_say names {\(open)} but with does not fill it. Nothing was run.",
                    remedy: "correct_arguments", "Fill {\(open)} in with as {found: \"<step>.<path>\"}, or leave then_say out and answer from the result.")
            }
        }
        return nil
    }

    @MainActor
    static func doorClosing(_ base: [String: JSONValue], _ proof: DoorClosingProof, turn: Turn) async -> JSONValue? {
        guard case .string(let words)? = base["then_say"] else { return nil }
        let slots: [String: JSONValue] = proof.own ? [:] : base["with"]?.objectValue ?? [:]
        var filled: [String: String] = [:]
        var because: String?
        if proof.previewed {
            because = "this was a preview"
        } else if !proof.settled {
            because = "the deed did not come back as said"
        } else if !proof.own, let unproven = proof.unproven {
            because = unproven
        } else if let permanent = proof.permanent {
            because = "\(permanent) cannot be undone"
        } else if !proof.own, proof.onlyRead, !slots.keys.contains(where: { words.contains("{\($0)}") }) {
            because = "the deed only read, and the words carry nothing it read: answer from the result"
        } else if let session = turn.verifiedSessionID ?? turn.session,
                  let arrival = await ChatTurnSteering.shared.waitingArrival(in: session) {
            because = "a \(arrival.subject) arrived"
        } else if !proof.own, let open = doorClosingNames(words).first(where: { slots[$0] == nil }) {
            because = "slot \(open) is not bound: with names no call it reads"
        } else {
            let zone = TimeZone.current
            for (name, slot) in slots.sorted(by: { $0.key < $1.key }) {
                let value: JSONValue
                do {
                    value = try doorFound(slot, came: proof.came, names: proof.names, previewed: proof.previewedSteps,
                        before: proof.steps + 1, used: { _ in }, said: true)
                } catch let unfound as DoorUnfound where unfound.onePage {
                    because = "slot \(name) speaks for the whole result, and " + unfound.why
                    break
                } catch {
                    because = "slot \(name) is not there: " + ((error as? DoorUnfound)?.why ?? error.localizedDescription)
                    break
                }
                switch value {
                case .int, .double, .bool: filled[name] = value.scalarText
                case .string(let text) where text.count <= 120 && !text.contains(where: \.isNewline):
                    filled[name] = NativeTimestampFormat.localInstant(text, in: zone)
                case .string: because = "slot \(name) is more than one line of 120 characters"
                case .array: because = "slot \(name) is a list, not a value"
                case .object: because = "slot \(name) is an object, not a value"
                case .null: because = "slot \(name) is null, not a value"
                }
                if because != nil { break }
            }
        }
        let rendered = proof.own ? words : doorFilled(words, filled)
        if because == nil, rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { because = "the words came out blank" }
        if because == nil, proof.own, rendered.utf8.count > ProviderToolResultPage.defaultMaxUTF8Bytes {
            because = "the words are longer than one result page: answer from the result"
        }
        if because == nil, proof.own, TurnTraceRedactor.redactText(rendered) != rendered {
            because = "the words carry what reads as a secret: answer from the result"
        }
        if because == nil, TurnEngine.dispatchCancelSignalled(turn.cancelFlagPath) { because = "the turn was stopped" }
        var said: [String: JSONValue] = ["stands": .bool(because == nil)]
        said[because == nil ? "words" : "because"] = .string(because ?? rendered)
        return .object(said)
    }

    static func doorCarriesFound(_ value: JSONValue) -> Bool {
        switch value {
        case .object(let fields):
            if doorReference(fields) != nil { return true }
            return fields.values.contains { doorCarriesFound($0) }
        case .array(let items): return items.contains { doorCarriesFound($0) }
        default: return false
        }
    }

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
        var onePage = false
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
                          before step: Int, used: (Int) -> Void, said: Bool = false) throws -> JSONValue {
        switch value {
        case .object(let fields):
            guard let (reference, only) = doorReference(fields) else {
                return .object(try fields.mapValues {
                    try doorFound($0, came: came, names: names, previewed: previewed, before: step, used: used, said: said)
                })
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
            var holder: (fields: [String: JSONValue], key: String)?
            var enclosing: [(fields: [String: JSONValue], key: String)] = []
            var inItem = false
            var soleLast: Bool?
            func readsOn(_ list: String?) -> Bool {
                guard let holder else { return false }
                return doorReadsOn(holder.fields, list: list) ?? enclosing.contains { doorIncomplete($0.fields) }
            }
            func sole(_ place: JSONValue) throws -> JSONValue {
                guard only, case .array(let items) = place else { return place }
                guard items.count == 1 else {
                    throw DoorUnfound(reference: reference, why: "\(reached) holds \(items.count)", notOne: true)
                }
                if let holder, readsOn(holder.key) {
                    throw DoorUnfound(reference: reference, why: "\(reached) holds one, but the read was one page of more",
                                      notOne: true, onePage: true)
                }
                inItem = true
                soleLast = true
                holder = nil
                enclosing = []
                return items[0]
            }
            for segment in segments.dropFirst() {
                if Int(segment) == nil { place = try sole(place) }
                let next: JSONValue?
                switch place {
                case .object(let fields):
                    next = fields[segment]
                    if let holder { enclosing.append(holder) }
                    holder = (fields, segment)
                case .array(let items):
                    next = Int(segment).flatMap { items.indices.contains($0) ? items[$0] : nil }
                    inItem = true
                    soleLast = false
                    holder = nil
                    enclosing = []
                default: next = nil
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
            if only, soleLast == false {
                throw DoorUnfound(reference: reference,
                    why: "\(reached) picks a member by its index, and only takes a list that holds exactly one; found chooses a member", notOne: true)
            }
            let number: Bool = switch bound {
            case .int, .double: true
            default: false
            }
            if said, !inItem, number, readsOn(nil) {
                throw DoorUnfound(reference: reference, why: "\(reached) is a number the read gave about itself, but the read was one page of more",
                                  onePage: true)
            }
            used(source)
            return bound
        case .array(let items):
            return .array(try items.map {
                try doorFound($0, came: came, names: names, previewed: previewed, before: step, used: used, said: said)
            })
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

    static func doorMisses(_ pattern: JSONValue, _ value: JSONValue?, at place: String,
                           said: Set<String> = [], receipt: JSONValue? = nil) -> [DoorMiss] {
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
            let returned = receipt.map(ToolResult.bareExpectAnswer) ?? value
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
            return doorMisses(shape["not"] ?? .null, value, at: place, said: said, receipt: receipt).isEmpty ? miss : []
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

    static let doorTotals = ["total", "total_size", "matched_count", "matching_sections", "matching_total", "total_pending"]
    static let doorOnward = ["next_offset", "next_cursor", "nextCursor", "next_page", "next_page_token", "nextPageToken", "next_after_id",
                             "continuation", "earlier_before", "source_continues"]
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
        let lists = fields.filter { $0.key != "argument_notes" }.compactMapValues(\.arrayValue)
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
        if leaf && number(fields[name]) || kept.values.contains(where: { number($0) }), doorReadsOn(fields, list: nil) == true {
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

    static func doorIncomplete(_ fields: [String: JSONValue]) -> Bool {
        let coverage = fields["coverage"]?.objectValue
        let status = fields["status"]?.stringValue
        return fields["partial"] == .bool(true) || status == "partial" || status == "incomplete" || fields["reply_truncated"] == .bool(true)
            || fields["total_is_complete"] == .bool(false) || (fields["source_continues"] ?? .null) != .null
            || fields["full_result_retained"] == .bool(false)
            || (fields["omitted_bytes"]?.numberValue(coercingStrings: false, finiteOnly: true) ?? 0) > 0
            || (coverage?["complete_in_declared_scope"] ?? coverage?["complete"]) == .bool(false)
    }

    static func doorReadsOn(_ fields: [String: JSONValue], list key: String?) -> Bool? {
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
        let lists = fields.filter { $0.key != "argument_notes" }.compactMapValues(\.arrayValue)
        func own(_ name: String, _ list: [JSONValue]) -> Bool? {
            guard doorListMarkers(name).contains(where: { fields[$0] != nil }) else { return nil }
            return [name + "_has_more", "has_more_" + name].contains { fields[$0] == .bool(true) }
                || [name + "_next_offset", "next_" + name + "_offset", "next_" + name].contains(where: given) || (number(name + "_offset") ?? 0) > 0
                || [name + "_omitted", "additional_" + name, name + "_truncated", name + "Truncated"].contains(where: more)
                || [name + "_total", "total_" + name, name + "_count"].contains { total in
                    fields[total].map { !doorSameNumber($0, .int(Int64(list.count)), strings: false) } ?? false
                }
        }
        if let key, let list = lists[key], let said = own(key, list) { return said }
        if key == nil, lists.contains(where: { own($0.key, $0.value) == true }) { return true }
        let strays = fields.keys.filter { name in
            guard let named = doorNamedList(name) else { return false }
            guard named != key, let there = fields[named] else { return true }
            return key == nil && there.arrayValue != nil
        }
        let holds = !lists.isEmpty
        let older = fields.keys.filter { $0.hasPrefix("older_before_") }
        if strays.contains(where: more) || (number("offset") ?? 0) > 0 || holds && ((number("start") ?? 0) > 0 || (number("skip") ?? 0) > 0)
            || (number("page") ?? 0) > 0 || fields["has_more"] == .bool(true) || more("truncated") || (number("omitted") ?? 0) > 0
            || ["more_matches_in_page", "at_limit", "limit_reached"].contains(where: { fields[$0] == .bool(true) })
            || doorOnward.contains(where: given) || older.contains(where: given) { return true }
        if let pages = number("page_count"), let page = number("page"), page + max(1, number("pages_read") ?? 1) < pages { return true }
        if lists.count == 1, fields["unit"] == nil, let sole = lists.first, key == nil || key == sole.key {
            let list = sole.value
            if doorTotals.contains(where: { (number($0) ?? 0) > Double(list.count) }) { return true }
            if let total = fields["total"] ?? fields["total_size"], doorSameNumber(total, .int(Int64(list.count)), strings: false) { return false }
            if fields["has_more"] == nil, !list.isEmpty, [number("limit"), number("row_cap")].contains(Double(list.count)) { return true }
        }
        let spoke = !strays.isEmpty || !older.isEmpty || fields["coverage"]?.objectValue != nil || number("page") != nil
            || (doorWhole + doorTotals + doorPaging).contains { fields[$0] != nil } || holds && (fields["start"] != nil || fields["skip"] != nil)
        return spoke ? false : nil
    }

    static func doorSaid(_ value: JSONValue?) -> Set<String> {
        switch value {
        case .object(let fields)?: fields.values.reduce(into: Set<String>()) { $0.formUnion(doorSaid($1)) }
        case .array(let items)?: items.reduce(into: Set<String>()) { $0.formUnion(doorSaid($1)) }
        default: Set([value?.scalarText].compactMap { $0 })
        }
    }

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
