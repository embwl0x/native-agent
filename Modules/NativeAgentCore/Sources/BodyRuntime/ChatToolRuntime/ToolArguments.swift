import SenseCore
import MacNerves
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import NativeAgentShared
// Blueprint: | `ToolArguments.swift` | Admit and normalize tool arguments against their declared schemas |

public enum ToolArguments {
    static func integerArgument(_ value: JSONValue?) -> Int? {
        switch value {
        case .int(let value): return Int(value)
        case .double(let value): return Int(exactly: value.rounded(.towardZero))
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    /// The door's three item-address words name one schema-declared field; bind it before validation, Trust and receipts read the call.
    public static func itemAddress<Value>(_ input: [String: Value], schema: JSONValue)
        -> (args: [String: Value], understood: [String]) {
        guard case .object(let properties)? = schema.objectValue?["properties"] else { return (input, []) }
        let words = ToolNameAliases.addressWords.sorted()
        let declared = words.filter { properties[$0] != nil }
        guard declared.count == 1, let target = declared.first, input[target] == nil else { return (input, []) }
        let supplied = words.filter { $0 != target && input[$0] != nil }
        guard supplied.count == 1, let source = supplied.first else { return (input, []) }
        var args = input
        args[target] = args.removeValue(forKey: source)
        return (args, ["understood \(source) as \(target)"])
    }

    public static func admitted(_ input: [String: JSONValue], tool canonical: String, schema: LLMToolSchema?, wake: JSONValue?,
                                recordShims: Bool = true) throws -> [String: JSONValue] {
        // Contacts owns its raw contract: nulls and numeric entries must not disappear or become strings before the owner can reject them.
        try MacContactsExecutor.validateArguments(tool: canonical, input: input)
        let input = ToolNameAliases.hostArgs(canonical, ToolNameAliases.doorArgs(canonical, ToolNameAliases.doorCall(canonical, input)))
        try SwiftToolDispatcher.validateDeskMutationArguments(canonical, input: input)
        let preserving: Set<String> = if canonical == "app" { ["expect"] }
            else if canonical == "ability_manage", input["verb"] == .string("save") { ["learned", "choices", "params"] }
            else if canonical == "sense_make" { ["learned", "choices"] }
            else { [] }
        let normalized: [String: JSONValue]
        if let schema {
            let parameters: JSONValue
            do {
                if let declared = ActionCatalog.catalog.tools[canonical], declared.args.bytes == schema.parametersJSON {
                    parameters = declared.args.schema
                } else {
                    parameters = try JSONValue.parse(schema.parametersJSON)
                }
            }
            catch {
                throw ToolFailureError("""
                    The catalog's input schema for \(canonical) could not be read: \(error.localizedDescription). Repair its registered schema \
                    before calling it again.
                    """,
                    effects: .none, owner: "Tool catalog", code: "tool_schema_unavailable",
                    instruction: "Repair the registered input schema for \(canonical).", recovery: .repair)
            }
            guard case .object = parameters else {
                throw ToolFailureError("The catalog's input schema for \(canonical) must be an object. Repair its registered schema before calling it again.",
                    effects: .none, owner: "Tool catalog", code: "tool_schema_unavailable",
                    instruction: "Repair the registered input schema for \(canonical).", recovery: .repair)
            }
            let input = itemAddress(input, schema: parameters).args
            normalized = MacContactsExecutor.parameters(for: canonical) != nil ? input
                : ToolArguments.normalized(input, schema: parameters, preserving: preserving, recordShims: recordShims)
            // A wake supplies input.wake, not the authored call's parameters. Native actions reached during that wake still admit their own args.
            let native = SwiftToolDispatcher.nativeCanonicalToolNames.contains(canonical)
                || AppActionBinding.declaredSchema(canonical) != nil
            if native || wake == nil {
                try DoorDecoder.admit(normalized, schema: parameters, transportMetadata: true, declaredKeysOnly: native)
            }
        } else if AuthoredToolEffects.isPrimitiveEffect(canonical) {
            normalized = input
        } else {
            throw ToolFailureError("No current input schema is available for \(canonical). Nothing ran.",
                effects: .none, owner: "Tool catalog", code: "tool_schema_unavailable",
                instruction: "Use app find to select an available current action, or repair its registered schema.", recovery: .repair)
        }
        if canonical == "desk_close" { try SwiftToolDispatcher.validateDeskClose(normalized) }
        return normalized
    }

    public static func normalized(_ input: [String: JSONValue], schema: JSONValue, preserving: Set<String> = [],
        recordShims: Bool = true) -> [String: JSONValue] {
        guard case .object(let schema) = schema,
              case .object(let properties)? = schema["properties"] else { return input }
        let required: [JSONValue]
        if case .array(let values)? = schema["required"] { required = values } else { required = [] }
        var result = input
        for (key, value) in input {
            guard let field = properties[key] else { continue }
            if preserving.contains(key), case .object(let shape) = field, shape["type"] == nil { continue }
            let normalized = normalizedValue(value, schema: field, recordShims: recordShims)
            if !required.contains(.string(key)), value == .null {
                result.removeValue(forKey: key)
                if recordShims { TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string("T01"), "site": .string(
                    "ToolArguments.swift:normalized")]), turn: nil) }
            } else {
                result[key] = normalized
            }
        }
        // Reapply declared clear_fields as empty strings on every pass so repeated normalization cannot erase a clear.
        if case .object(let clear)? = properties["clear_fields"], case .object(let items)? = clear["items"],
           case .array(let allowed)? = items["enum"], case .array(let names)? = result["clear_fields"] {
            for case .string(let name) in names where allowed.contains(.string(name)) && properties[name] != nil
                && !required.contains(.string(name)) && result[name] == nil {
                result[name] = .string("")
            }
        }
        return result
    }
    private static func normalizedValue(_ value: JSONValue, schema: JSONValue, recordShims: Bool = true) -> JSONValue {
        guard case .object(let field) = schema else { return value }
        for key in ["anyOf", "oneOf"] {
            if case .array(let variants)? = field[key] {
                // Preserve an already accepted form. Otherwise only one declared form may accept the normalized value; never choose a union arm.
                if let accepted = variants.first(where: { value.schemaProblem(schema: $0) == nil }) {
                    return normalizedValue(value, schema: accepted, recordShims: recordShims)
                }
                let forms = variants.map { ($0, normalizedValue(value, schema: $0, recordShims: recordShims)) }
                    .filter { $0.1.schemaProblem(schema: $0.0) == nil }
                return forms.count == 1 ? forms[0].1 : value
            }
        }
        if case .object(let object) = value { return .object(normalized(object, schema: schema, recordShims: recordShims)) }
        if case .array(let values) = value, let items = field["items"] {
            return .array(values.map { normalizedValue($0, schema: items, recordShims: recordShims) })
        }
        let types: [JSONValue] = if case .array(let types)? = field["type"] { types }
            else { field["type"].map { [$0] } ?? [] }
        let declared = types.filter { $0 != .string("null") }
        guard declared.count == 1, let type = declared.first else { return value }
        if type == .string("array"), let items = field["items"], case .object(let item) = items {
            let scalar: [JSONValue] = [.string("string"), .string("number"), .string("integer"), .string("boolean")]
            let itemTypes = if case .array(let types)? = item["type"] { types.filter { $0 != .string("null") } }
                else { item["type"].map { [$0] } ?? [] }
            if itemTypes.count == 1, itemTypes.allSatisfy(scalar.contains),
               value != .null {
                let element = normalizedValue(value, schema: items, recordShims: recordShims)
                if element.schemaProblem(schema: items) == nil { return .array([element]) }
            }
        }
        // A bare value where the form is an object of one required field is that field's value: {"cron":"0 7 * * *"} is
        // {"cron":{"expression":"0 7 * * *"}}, as the scheduler's own timing reads cron and expression alike.
        if type == .string("object"), case .object(let inner)? = field["properties"], inner.count == 1, let only = inner.first,
           field["required"] == .array([.string(only.key)]) {
            switch value {
            case .string, .int, .double, .bool:
                let wrapped = JSONValue.object([only.key: normalizedValue(value, schema: only.value, recordShims: recordShims)])
                if wrapped.schemaProblem(schema: schema) == nil { return wrapped }
            default: break
            }
        }
        if case .double(let number) = value, type == .string("integer"), let integer = Int64(exactly: number) {
            return .int(integer)
        }
        if type == .string("string") {
            if case .int(let number) = value { return .string(String(number)) }
            if case .double(let number) = value, number.isFinite { return .string(String(number)) }
        }
        if case .string(let text) = value {
            if type == .string("boolean"), text == "true" || text == "false" { return .bool(text == "true") }
            if type == .string("integer") || type == .string("number"),
               let parsed = try? JSONValue.parse(Data(text.utf8)) {
                if case .int(let integer) = parsed,
                   let original = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
                   original == Decimal(integer) { return parsed }
                if case .double(let number) = parsed, number.isFinite,
                   // Reject numeric spellings that lose significant digits.
                   let original = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
                   let represented = Decimal(string: String(number), locale: Locale(identifier: "en_US_POSIX")),
                   original == represented {
                    if type == .string("number") { return parsed }
                    if let integer = Int64(exactly: number) { return .int(integer) }
                }
            }
        }
        return value
    }
}
