import SenseCore
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import MacNerves
import ProviderRouting
import MindCore
import NativeAgentShared
// Blueprint: | `AppActions+Discovery.swift` | Guides, schema constraints, examples, argument binding and call advice |

extension AppActions {
    public static let guided: Set<String> = ["mac.act", "files.read", "memory.commit", "chat.new", "chat.list"]

    private static let guideArgs: [String: Set<String>] = ["files.read": ["offset", "version"],
        "memory.commit": ["provenance", "provenance_by", "since", "person"]]

    private static func argumentGuide(_ action: AppAction, schema: LLMToolSchema) throws -> [String] {
        guard guided.contains(action.id) else { return [] }
        let lines = try ToolSignature.params(schema.parametersJSON, limit: .max)
        guard let names = guideArgs[action.id] else { return lines }
        return lines.filter { names.contains(String($0.prefix { $0 != ":" })) }
    }

    static func disabledTools(_ asked: [String], abilities: AbilityStore, snapshot: AbilityStore.CatalogSnapshot) throws -> [JSONValue] {
        let states: Set<String> = ["off", "disabled", "stopped"]
        guard asked.contains(where: states.contains) else { return [] }
        let subject = asked.filter { !states.contains($0) }
        guard case .array(let rows) = try abilities.registry(snapshot, kind: .part) else { return [] }
        return rows.compactMap { value in
            guard case .object(let row) = value, row["status"] == .string("disabled"),
                  case .string(let id)? = row["id"] else { return nil }
            let description: String = if case .string(let text)? = row["description"] { text } else { "" }
            guard subject.isEmpty || hits(wordSet("authored tools abilities " + id + " " + description), subject) > 0 else { return nil }
            return .object(["page": .string("tools"), "item": .string(id), "status": .string("disabled"),
                "runnable": .bool(false), "description": .string(description)])
        }
    }

    static let foldSchemas: [String: LLMToolSchema] = Dictionary(uniqueKeysWithValues:
        ToolDispatcher.nativeToolDescriptors.values.filter { ToolNameAliases.foldedTools[$0.name] != nil }
            .map { ($0.name, $0.schema) } + AppToolExecutor.appToolSchemas(includeDoor: false).map { ($0.name, $0) })

    private static let argumentWords = try! NSRegularExpression(pattern: #"\b[a-z][a-z0-9_]*\b"#)

    static func argumentProse(_ text: String, tool: String) -> String {
        if let names = ToolNameAliases.doorArgNames[tool] {
            let result = NSMutableString(string: text)
            for match in argumentWords.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                guard let range = Range(match.range, in: text) else { continue }
                let key = String(text[range])
                if let name = names[key] {
                    let before = text[..<range.lowerBound], after = text[range.upperBound...]
                    let quoted = (before.last == "\"" && after.first == "\"")
                        || (before.last == "`" && after.first == "`")
                    let argument = quoted || after.hasPrefix(":") || after.hasPrefix("=")
                        || after.hasPrefix(" only (") || after.hasPrefix(" peer:")
                    if !["name", "path"].contains(key) || argument {
                        result.replaceCharacters(in: match.range, with: name)
                    }
                }
            }
            return result as String
        }
        return text
    }

    static func guideItem(_ item: String) -> (id: String, topic: String)? {
        guard item.hasPrefix("guide:") else { return nil }
        let parts = item.dropFirst(6).split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let id = parts.first, !id.isEmpty else { return nil }
        return (String(id), parts.count == 2 ? String(parts[1]) : "")
    }

    public static func about(_ action: AppAction, topic: String = "") throws -> String {
        let answer = action.answerForm.spelled()
        if topic == "returns" { return answer }
        var parts = action.topics
        let label: String
        var lines: [String] = []
        func wording(_ text: String) -> String {
            ToolNameAliases.foldedProse(argumentProse(text, tool: action.tool))
        }
        if action.id == "record.read" {
            label = action.line
        } else if let schema = action.schema {
            if action.isFold && (action.input.isEmpty || action.args.isEmpty) {
                label = wording(schema.description)
                lines = try argumentGuide(action, schema: schema).map(wording)
            } else {
                label = wording(action.label)
                let names = Set(action.args.flatMap { arg in
                    String(arg.prefix { $0 != ":" && $0 != "?" }).split(separator: "|").map(String.init)
                })
                let renamed = Dictionary(action.rename.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
                lines = try ToolSignature.params(schema.parametersJSON, limit: .max).compactMap { line -> String? in
                    let host = String(line.prefix { $0 != ":" && $0 != " " })
                    let name = renamed[host] ?? host
                    guard names.isEmpty || names.contains(name) else { return nil }
                    return wording(name + line.dropFirst(host.count))
                }
                if lines.isEmpty { lines = action.args }
            }
        } else {
            label = action.label
            lines = action.args
        }
        let args = lines.joined(separator: lines == action.args ? ", " : "\n")
        let warning = action.warn.isEmpty ? "" : "\nBefore running: " + action.warn
        let usage = label + warning
        let whole = ([usage, args.isEmpty ? "" : "Args: " + args] + parts.map(\.words) + ["Returns: " + answer])
            .filter { !$0.isEmpty }.joined(separator: "\n")
        if topic == "all" || topic.isEmpty && parts.isEmpty && whole.count <= 3_200 { return whole }
        parts.append(("usage", usage))
        if !args.isEmpty { parts.append(("args", args)) }
        if let part = parts.first(where: { $0.name == topic }) { return part.words }
        let arguments: [String] = lines == action.args ? [] : lines.compactMap { line -> String? in
            guard let end = line.firstIndex(of: ":") else { return nil }
            return String(line[..<end])
        }
        if !topic.isEmpty, let line = lines.first(where: { $0 == topic || $0.hasPrefix(topic + ":") || $0.hasPrefix(topic + "?") }) { return line }
        let lead = action.opening.isEmpty ? (action.reaches == .send ? usage : firstSentence(label) + warning) : action.opening
        let names = (parts.map(\.name) + ["returns", "all"]).joined(separator: ", ")
        let keys = arguments.isEmpty ? "" : " Or an argument (" + arguments.joined(separator: ", ") + ")."
        let missing = topic.isEmpty ? "" : "No such topic. "
        let menu = "Open item guide:\(action.id):<topic> for " + names + "."
        return lead + "\n" + missing + menu + keys + action.answering
    }

    static func pluralKeys(_ action: AppAction, properties: [String: JSONValue]) -> [String] {
        func scalar(_ schema: JSONValue) -> Bool {
            guard case .object(let property) = schema else { return false }
            let scalarTypes: Set<String> = ["string", "boolean", "integer", "number", "null"]
            if case .string(let type)? = property["type"] { return scalarTypes.contains(type) }
            if case .array(let types)? = property["type"] {
                return types.contains { if case .string(let type) = $0 { scalarTypes.contains(type) } else { false } }
            }
            for key in ["anyOf", "oneOf"] {
                if case .array(let variants)? = property[key] { return variants.contains(where: scalar) }
            }
            if case .array(let variants)? = property["allOf"] { return variants.contains(where: scalar) }
            let values = if case .array(let values)? = property["enum"] { values } else { property["const"].map { [$0] } ?? [] }
            return values.contains { if case .array = $0 { false } else if case .object = $0 { false } else { true } }
        }
        func takesList(_ schema: JSONValue) -> Bool {
            guard case .object(let property) = schema else { return false }
            if property["type"] == .string("array") { return true }
            if case .array(let types)? = property["type"], types.contains(.string("array")) { return true }
            for key in ["anyOf", "oneOf", "allOf"] {
                if case .array(let variants)? = property[key], variants.contains(where: takesList) { return true }
            }
            return false
        }
        return properties.filter { key, value in !action.secretArgs.contains(key) && scalar(value) && !takesList(value) }.keys.sorted()
    }

    static func project(_ action: AppAction) throws -> DoorActionArguments.Projection {
        let native = try action.schema.map { try JSONValue.parse($0.parametersJSON) }
        let properties: [String: JSONValue]
        if let native {
            guard case .object(let root) = native else {
                throw ToolFailureError("""
                    \(action.id)'s declared parameter schema is not an object. Repair its owning schema before using this action.
                    """, effects: .none, code: "action_schema_unavailable")
            }
            if let value = root["properties"] {
                guard case .object(let props) = value else {
                    throw ToolFailureError("""
                        \(action.id)'s declared parameter schema properties are not an object. Repair its owning schema before using this action.
                        """, effects: .none, code: "action_schema_unavailable")
                }
                properties = props
            } else { properties = [:] }
        } else { properties = [:] }
        var props: [String: JSONValue] = [:]
        var required: [JSONValue] = []
        var example: [String: JSONValue] = [:]
        for spec in action.argSpecs {
            for name in spec.names {
                if native != nil {
                    let nativeName = action.rename[name] ?? name
                    let property: JSONValue
                    if let declared = properties[nativeName] { property = declared }
                    else if case .object(let root)? = native,
                            case .array(let required)? = root["required"], required.contains(.string(nativeName)) {
                        property = .object([:])
                    } else {
                        throw ToolFailureError("""
                            \(action.id)'s schema does not declare \(name). Repair its owning action/schema declaration before using it.
                            """, effects: .none, code: "action_schema_unavailable")
                    }
                    props[name] = property
                } else if let field = spec.shape.schema {
                    props[name] = field
                } else {
                    throw ToolFailureError("\(action.id) needs its declared schema for \(name).", effects: .none, code: "action_schema_unavailable")
                }
                if !spec.optional, name == "id" || name.hasSuffix("_id"), case .object(var property)? = props[name] {
                    property["minLength"] = .int(1)
                    props[name] = .object(property)
                }
                if spec.names.count > 1, name == "ids" {
                    let one = action.rename["id"] ?? "id"
                    props[name] = .object(["type": .string("array"),
                        "items": (properties[one] ?? spec.shape.schema).flatMap { ThingArgument.kind($0) == nil ? nil : $0 } ?? .object(["type": .string("string")])])
                }
            }
            if !spec.optional, spec.names.count == 1, let name = spec.names.first {
                required.append(.string(name))
                example[name] = ToolSignature.example(props[name] ?? .object([:]), name: name)
            }
        }
        var args: [String: JSONValue] = if action.folded, action.input.isEmpty, let native,
            case .object(let fields) = ToolNameAliases.doorSchema(action.tool, native) { fields }
        else if action.authored || action.argSpecs.isEmpty && action.input.isEmpty, case .object(let fields)? = native { fields }
        else { ["type": .string("object"), "properties": .object(props),
            "required": .array(required),
            "additionalProperties": .bool(action.argSpecs.isEmpty &&
                (action.partAction || ToolNameAliases.authoredTool(action.id) != nil))] }
        if action.folded, args["additionalProperties"] == nil { args["additionalProperties"] = .bool(false) }
        let ways = action.arguments.ways
        if !ways.isEmpty, args["anyOf"] == nil, args["oneOf"] == nil {
            args["anyOf"] = .array(ways.map(\.rule))
        }
        let bound = action.input.filter { props[$0.key] != nil }
        func call(_ given: [String: JSONValue]) -> JSONValue {
            var made: [String: JSONValue] = ["action": .string(action.id), "args": .object(given.merging(bound) { _, bound in bound })]
            if action.irreversible { made["preview"] = .bool(true) }
            return .object(made)
        }
        let declared = action.arguments.examples
        let forms = ways.isEmpty ? (declared.isEmpty ? [example] : declared) : ways.map { $0.example(example, properties: props) }
        let schema = JSONValue.object(args)
        return .init(schema: schema, form: Result {
            if action.id == "record.read" { return action.signature }
            if !ways.isEmpty { return action.id + "(" + action.arguments.parameters(compact: true) + ")" }
            let object = schema.foundationObject
            if !JSONSerialization.isValidJSONObject(object) {
                _ = try JSONSerialization.jsonObject(with: schema.serializedData(pretty: false))
            }
            return try ToolSignature.call(action.id, schema: object)
        },
                     example: call(forms[0]), examples: forms.count > 1 ? forms.map(call) : [], plural: pluralKeys(action, properties: props))
    }

    struct Availability: Sendable {
        let permissions: MacIntegrationPermissionStore.Snapshot?
        let failure: JSONValue?
        let chromeBlocker: String?

        init(_ actions: [AppAction], root: URL) async throws {
            chromeBlocker = actions.contains(where: { $0.tool.hasPrefix("browser.chrome_") }) && !BrowserConnectionMirror.usesChrome
                ? BrowserConnectionMirror.guidance : nil
            do {
                permissions = actions.contains { $0.schema?.macIntegration != nil }
                    ? try await MacIntegrationPermissionStore(dataRoot: root).snapshotChecked() : nil
                failure = nil
            } catch is CancellationError { throw CancellationError() }
            catch {
                permissions = nil
                failure = ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)
            }
        }

        func blocker(_ action: AppAction) -> String? {
            if let chromeBlocker, action.tool.hasPrefix("browser.chrome_"),
               ToolNameAliases.chromeVerbs.contains(String(action.tool.dropFirst("browser.chrome_".count))) {
                return chromeBlocker
            }
            guard let gate = action.schema?.macIntegration else { return nil }
            return permissions?.readiness.refusal(integration: gate.integration, mode: gate.mode)
        }
    }

    static func discovery(_ action: AppAction, projection: DoorActionArguments.Projection, full: Bool) -> [String: JSONValue] {
        var result = action.effectFields()
        result["page"] = .string(action.page)
        result["action"] = .string(full ? action.discoveryLine : action.line)
        result["example"] = projection.example
        if !action.readWhen.isEmpty { result["read_when"] = .object(action.readWhen) }
        guard full else { return result }
        result["args_schema"] = projection.schema
        result["returns"] = .string(ActionAnswers.whole(action))
        if !projection.examples.isEmpty { result["examples"] = .array(projection.examples) }
        let plural = projection.plural
        if !plural.isEmpty, action.isFold || action.read || !action.readWhen.isEmpty {
            result["door_expansion"] = .object(["scalar_arguments": .array(plural.map(JSONValue.string)),
                "max_list_arguments": .int(1),
                "note": .string("""
                    One nonempty list runs once per value. Only reads continue after failure or a user wait.
                    """)])
        }
        if !action.returnedScope.isEmpty { result["scope"] = .string(action.returnedScope) }
        if !action.read { result["version_note"] = .string("Optional expected_version takes page version.") }
        return result
    }

    static func boundArguments(_ action: AppAction, _ given: [String: JSONValue], schema: JSONValue?) throws
        -> (args: [String: JSONValue], understood: [String]) {
        try boundArguments(action, given, schema: schema, known: { $0 }, make: { $0 },
            accepts: { $0.schemaProblem(schema: $1) == nil })
    }

    static func boundArguments<Value>(_ action: AppAction, _ given: [String: Value], schema: JSONValue?,
        known: (Value) -> JSONValue?, make: (JSONValue) -> Value, accepts: (Value, JSONValue) -> Bool) throws
        -> (args: [String: Value], understood: [String]) {
        func named(_ key: String) -> Bool {
            action.argumentReferences[key] != nil || action.argumentNames.values.contains { $0.contains(key) }
        }
        func reasonFree(_ args: [String: Value], _ properties: [String: JSONValue]) -> [String: Value] {
            properties["why"] == nil && !named("why") ? args.filter { $0.key != "why" } : args
        }
        guard let schema, case .object(let properties)? = schema.objectValue?["properties"] else { return (reasonFree(given, [:]), []) }
        let input = reasonFree(given, properties)
        var address = action.stopRead == nil ? ToolArguments.itemAddress(input, schema: schema) : (args: input, understood: [String]())
        var words = address.args.compactMapValues(known)
        if words.count == address.args.count {
            let changes = AppAction.understand(action.id, &words)
            if !changes.isEmpty {
                address.args = words.mapValues(make)
                address.understood += changes
            }
        }
        let said = words
        if said.count == address.args.count, let whole = ThingArgument.whole(said, in: properties) { address.args = [whole.name: make(whole.thing)] }
        var given = address.args
        for (key, value) in address.args {
            guard let property = properties[key], let word = known(value) else { continue }
            let handed = try ThingArgument.versioned(word, schema: property, in: properties, arguments: said, read: action.id == "make.read")
            let reduced = ThingArgument.reduced(handed, schema: property)
            if reduced != word { given[key] = make(reduced) }
            for (name, word) in ThingArgument.beside(handed, schema: property, in: properties) where given[name].flatMap(known) ?? .null == .null {
                given[name] = make(word)
            }
        }
        lazy var beside = given.filter { properties[$0.key] == nil }.compactMapValues(known)
        for (key, value) in given {
            guard let property = properties[key], ThingArgument.kind(property) != nil,
                  let id = known(value), id.scalarText != nil, let thing = ThingArgument.joined(id, beside, schema: property) else { continue }
            given[key] = make(.object(thing))
            for name in thing.keys where name != key {
                given.removeValue(forKey: name)
                beside.removeValue(forKey: name)
            }
        }
        if action.id == "ability.save", given.keys.contains(where: Parts.saveAliases.contains) {
            return (given, address.understood)
        }
        let unknown = given.keys.filter { properties[$0] == nil }.sorted { left, right in
            named(left) == named(right) ? left < right : named(left)
        }
        guard action.stopRead == nil, !unknown.isEmpty, schema.objectValue?["additionalProperties"] == .bool(false) else { return (given, address.understood) }
        func requiredNames(_ schema: JSONValue, in args: [String: Value]) -> Set<String> {
            let fields = schema.objectValue ?? [:]
            var names = Set((fields["required"]?.arrayValue ?? []).compactMap(\.stringValue))
            for child in fields["allOf"]?.arrayValue ?? [] { names.formUnion(requiredNames(child, in: args)) }
            for key in ["anyOf", "oneOf"] {
                if let variants = fields[key]?.arrayValue {
                    let missing = variants.map { requiredNames($0, in: args) }
                    if !missing.contains(where: \.isEmpty) { for form in missing { names.formUnion(form) } }
                }
            }
            return names.filter { args[$0] == nil }
        }
        func declaresType(_ schema: JSONValue, value: Value) -> Bool {
            guard let fields = schema.objectValue else { return false }
            if fields["type"] != nil || fields["const"] != nil || fields["enum"] != nil { return true }
            return ["anyOf", "oneOf", "allOf"].contains { key in
                (fields[key]?.arrayValue ?? []).contains { declaresType($0, value: value) && accepts(value, $0) }
            }
        }
        var bound = given, understood = address.understood
        for key in unknown {
            if bound[key] == nil { continue }
            guard !key.hasPrefix("__"), let argument = given[key], known(argument) != .null else { return (given, address.understood) }
            let reference = action.argumentReferences[key]
            let declared = reference.map { [$0.parameter] }
                ?? action.argumentNames.keys.filter { action.argumentNames[$0]?.contains(key) == true }
            let translated: Value
            if let reference, let value = known(argument) {
                guard let text = value.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return (given, address.understood)
                }
                translated = make(.string(text.hasPrefix(reference.prefix) ? text : reference.prefix + text))
            } else { translated = argument }
            guard !declared.isEmpty || !action.irreversible else { return (given, address.understood) }
            let candidates = (declared.isEmpty ? Array(requiredNames(schema, in: bound)) : declared).filter { name in
                guard bound[name] == nil, let property = properties[name] else { return false }
                let meaning: Value
                if let meanings = action.argumentValues[name], let value = known(argument) {
                    guard let spelling = value.stringValue, let translated = meanings[spelling] else { return false }
                    meaning = make(translated)
                } else { meaning = translated }
                return declaresType(property, value: meaning) && accepts(meaning, property)
            }
            let slots = Set(candidates.map { name in action.argSpecs.first { $0.names.contains(name) }?.names.first ?? name })
            guard slots.count == 1, let slot = slots.first,
                  let name = candidates.contains(slot) ? slot : candidates.sorted().first else { return (given, address.understood) }
            if let meanings = action.argumentValues[name], let spelling = known(argument)?.stringValue, let translated = meanings[spelling] {
                bound[name] = make(translated)
            } else { bound[name] = translated }
            bound.removeValue(forKey: key)
            understood.append("understood \(key) as \(name)")
            for qualifier in reference?.qualifiers ?? [] {
                guard let value = bound[qualifier] else { continue }
                guard properties[qualifier] == nil, !qualifier.hasPrefix("__"),
                      accepts(value, .object(["type": .string("string"), "minLength": .int(1)])) else { return (given, address.understood) }
                bound.removeValue(forKey: qualifier)
                understood.append("understood \(qualifier) as context for \(key); the exact reference identifies its source")
            }
        }
        return (bound, understood)
    }

    static func determinedCall(_ advice: JSONValue) -> [String: JSONValue]? {
        guard let fields = advice.objectValue, fields["action"]?.stringValue != nil, fields["args"]?.objectValue != nil else { return nil }
        return fields
    }

    static func callAdvice(_ action: AppAction, input: [String: JSONValue]) throws -> JSONValue {
        let projection = try action.arguments.projection(action)
        if let read = action.stopRead?(input["args"]?.objectValue ?? [:]) {
            return .array([.object(["read_with": read, "choices": .string(action.arguments.choices)])])
        }
        let schema = projection.schema
        let properties = schema.objectValue?["properties"]?.objectValue ?? [:]
        if case .object(let given) = input["args"] ?? .object([:]) {
            let bound = try boundArguments(action, given, schema: schema).args
            let corrected = try AppToolExecutor.normalizedCallArguments(action, bound, schema: schema, recordShims: false)
            if JSONValue.object(AppToolExecutor.doorValidationArgs(action, corrected)).schemaProblem(schema: schema) == nil {
                var call: [String: JSONValue] = ["action": .string(action.id), "args": .object(corrected)]
                for key in ["preview", "expected_version"] { call[key] = input[key] }
                return .object(call)
            }
        }
        let given = input["args"]?.objectValue ?? [:]
        let supplied = Set(given.keys)
        func shared(_ form: JSONValue) -> Int { (form.objectValue?["args"]?.objectValue ?? [:]).keys.filter(supplied.contains).count }
        let ways = action.arguments.ways
        let forms = projection.examples
        let example: JSONValue
        if !ways.isEmpty, ways.count == forms.count {
            func score(_ way: DoorActionArguments.Way) -> Int {
                let matches = way.keys.filter(supplied.contains).count
                let conflicts = way.without.filter(supplied.contains).count
                return matches * 2 - conflicts * 3 + way.fixed.filter { given[$0.key] == $0.value }.count
            }
            example = ways.indices.max { score(ways[$0]) < score(ways[$1]) }.map { forms[$0] } ?? projection.example
        } else { example = forms.max { shared($0) < shared($1) } ?? projection.example }
        var shape: [String: JSONValue] = ["action": .string(action.id), "args_schema": schema, "example": example]
        if !ways.isEmpty { shape["choices"] = .string(action.arguments.choices) }
        shape["supplied_args"] = input["args"]
        if var call = example.objectValue {
            var args = call["args"]?.objectValue ?? [:]
            for (key, value) in input["args"]?.objectValue ?? [:] {
                guard let property = properties[key], value.schemaProblem(schema: property) == nil else { continue }
                var proposed = args
                proposed[key] = value
                if JSONValue.object(proposed).schemaProblem(schema: schema) == nil { args = proposed }
            }
            call["args"] = .object(args)
            for key in ["preview", "expected_version"] { if let value = input[key] { call[key] = value } }
            shape["proposed_call"] = .object(call)
            shape["instruction"] = .string("Review this proposed form against supplied_args; fill missing values before sending it. Nothing ran.")
        }
        return .array([.object(shape)])
    }

    static func callAdvice(_ id: String, input: [String: JSONValue], pages: [String: QuietToolPage], dataRoot: URL,
                           memory: MemoryStore, turn: Turn?) async throws -> JSONValue {
        if let action = try action(id, dataRoot: dataRoot, turn: turn) {
            return try callAdvice(action, input: input)
        }
        let intent = words(id).joined(separator: " ")
        let ranking = try await ranked(intent, pages: pages, dataRoot: dataRoot, memory: memory, purpose: .advice, turn: turn)
        let close = Array(matchedActions(ranking.actions).prefix(6))
        let nearest = close.filter(\.read) + close.filter { !$0.read }
        var suggestions: [JSONValue] = [], gaps: [JSONValue] = []
        if let family = id.split(separator: ".").first.map({ AppDoorNames.resolve(String($0)) }), let page = pages[family] {
            suggestions.append(.object(["page": .string(page.id), "effects": .string("read"), "summary": .string(page.summary),
                                        "example": .object(["page": .string(page.id)])]))
        }
        for action in nearest {
            do {
                let projection = try action.arguments.projection(action)
                suggestions.append(.object(["action": .string(action.id), "effects": .string(action.read ? "read" : "changes something"),
                    "args_schema": projection.schema, "example": projection.example]))
            } catch {
                gaps.append(.object(["action": .string(action.id),
                    "schema_gap": ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none)]))
            }
            if suggestions.count >= 3 { break }
        }
        if !gaps.isEmpty { return .object(["actions": .array(suggestions), "schema_gaps": .array(gaps)]) }
        return .array(suggestions)
    }

    static func firstSentence(_ text: String) -> String {
        guard let end = text.range(of: ". ") else {
            return text.hasSuffix(".") ? String(text.dropLast()) : text
        }
        return String(text[..<end.lowerBound])
    }
}
