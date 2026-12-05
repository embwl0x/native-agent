import SenseCore
import Foundation
import PersistenceCore
import DeskCore
// Blueprint: | `Parts+Parameters.swift` | Declared input and save schemas |

extension Parts {
    static func params(_ value: JSONValue) throws -> (params: [String: JSONValue], readOnly: Bool) {
        let shape = """
            Each param is a description string (a leading string, int/integer, number, bool/boolean, list/array or object, optionally after optional, \
            sets its type; otherwise string; ? on the type or the word optional marks it optional; words end at whitespace, commas, colons or \
            parentheses), or {type, description?, ...schema constraints}.
            """
        guard case .object(let fields) = value else { throw PartError.saveRefusal("params maps each input name to its type. " + shape) }
        func read(_ fields: [String: JSONValue]) throws -> [String: JSONValue] {
            var params: [String: JSONValue] = [:]
            for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
                guard name.range(of: parameterNamePattern, options: .regularExpression) != nil else {
                    throw PartError.saveRefusal("params.\(name): a param name is a letter or _ then up to 63 letters, digits or _.")
                }
                let given = parameterType(value) ?? "", optional = given.hasSuffix("?")
                let base = optional ? String(given.dropLast()) : given
                guard let type = parameterTypes[base] else {
                    throw PartError.saveRefusal("params.\(name)'s type is " + (given.isEmpty ? "missing" : "\"\(given)\"") + ". " + shape)
                }
                let spelled = type + (optional ? "?" : "")
                guard var declaration = parameterDeclaration(value) else { throw PartError.saveRefusal("params.\(name) has no parameter declaration. " + shape) }
                if let description = declaration["description"] {
                    guard case .string(let text) = description, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw PartError.saveRefusal("params.\(name).description is nonempty text, or leave description out.")
                    }
                }
                declaration["type"] = .string(spelled)
                if let problem = JSONValue.null.schemaProblem(schema: try inputProperty(.object(declaration))), problem.keyword == "schema" {
                    throw PartError.saveRefusal("params.\(name): \(problem.words).")
                }
                params[name] = .object(declaration)
            }
            return params
        }
        // A type-bearing value names a parameter, including parameters named type or properties.
        let namedParameters = fields.values.allSatisfy { parameterType($0) != nil }
        if !namedParameters, fields["type"] == .string("object"), case .object(let properties)? = fields["properties"] {
            if let stray = fields.keys.sorted().first(where: { !["type", "properties", "required", "additionalProperties", "readOnly"].contains($0) }) {
                throw PartError.saveRefusal("params takes no \(stray); put each parameter's constraints in properties.")
            }
            guard fields["additionalProperties"] == nil || fields["additionalProperties"] == .bool(false) else {
                throw PartError.saveRefusal("params.additionalProperties is false or left out: an ability takes only its declared params.")
            }
            guard fields["readOnly"] == nil || fields["readOnly"] == .bool(true) || fields["readOnly"] == .bool(false) else {
                throw PartError.saveRefusal("params.readOnly is a Boolean.")
            }
            var required: Set<String> = []
            if let names = fields["required"] {
                guard case .array(let list) = names, list.allSatisfy({ if case .string = $0 { true } else { false } }) else {
                    throw PartError.saveRefusal("params.required is a list of param names.")
                }
                required = Set(JSONValue.stringArray(names))
                if let stray = required.sorted().first(where: { properties[$0] == nil }) {
                    throw PartError.saveRefusal("params.required names \(stray), which properties does not declare.")
                }
            }
            for name in required {
                if let type = parameterType(properties[name]), type.hasSuffix("?") {
                    throw PartError.saveRefusal("params.\(name) is required and has an optional type; choose one meaning.")
                }
            }
            var flat = properties
            for (name, value) in properties where !required.contains(name) {
                guard let type = parameterType(value), !type.hasSuffix("?") else { continue }
                guard var declaration = parameterDeclaration(value) else { continue }
                declaration["type"] = .string(type + "?"); flat[name] = .object(declaration)
            }
            return (try read(flat), fields["readOnly"] == .bool(true))
        }
        return (try read(fields), false)
    }

    private static func inputProperty(_ value: JSONValue) throws -> JSONValue {
        let types = ["string": "string", "int": "integer", "number": "number", "bool": "boolean", "list": "array", "object": "object"]
        guard let type = parameterType(value), let jsonType = types[type.hasSuffix("?") ? String(type.dropLast()) : type] else {
            throw PartError.invalid("A parameter has no canonical type. Nothing was saved.")
        }
        guard var property = parameterDeclaration(value) else { throw PartError.invalid("A parameter declaration is missing. Nothing was saved.") }
        property["type"] = .string(jsonType)
        return .object(property)
    }

    static func inputSchema(_ params: [String: JSONValue], readOnly: Bool = false) throws -> JSONValue {
        let properties = try params.mapValues(inputProperty)
        var required: [JSONValue] = []
        for (name, value) in params.sorted(by: { $0.key < $1.key }) {
            guard let type = parameterType(value) else { throw PartError.invalid("params.\(name) has no type. Nothing was saved.") }
            if !type.hasSuffix("?") { required.append(.string(name)) }
        }
        var schema: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties),
            "required": .array(required),
            "additionalProperties": .bool(false)]
        if readOnly { schema["readOnly"] = .bool(true) }
        return .object(schema)
    }

    static func parameterType(_ value: JSONValue?) -> String? {
        parameterDeclaration(value).flatMap { $0["type"]?.stringValue }
    }

    /// Strings retain their description. Words end at whitespace, commas, colons or parentheses; the leading type may follow optional.
    /// A ? on that type or the word optional anywhere marks optionality, even when an untyped description names a string.
    private static func parameterDeclaration(_ value: JSONValue?) -> [String: JSONValue]? {
        if case .object(let declaration)? = value { return declaration }
        guard case .string(let supplied)? = value else { return nil }
        let description = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty else { return nil }
        let words = description.lowercased().split { $0.isWhitespace || $0 == "," || $0 == ":" || $0 == "(" || $0 == ")" }
        let word = words.first == "optional" ? words.dropFirst().first : words.first
        let questioned = word?.hasSuffix("?") == true
        let base = word.map { questioned ? String($0.dropLast()) : String($0) }
        let declaredType = base.flatMap { parameterTypes[$0] }
        let optional = words.contains("optional") || (questioned && declaredType != nil)
        return ["type": .string((declaredType ?? "string") + (optional ? "?" : "")), "description": .string(description)]
    }

    /// Runner verbs and malformed references cannot become action IDs; a bare action id (undo) can, as its member form app.undo() does.
    public static func dependencyID(_ spelled: String) -> String? {
        let id = spelled.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if id == "find" { return id }
        let bare = id.hasPrefix("app.") ? String(id.dropFirst(4)) : id
        guard !OwnedProgram.verbs.contains(bare), !["app", "call"].contains(bare) else { return nil }
        return id.range(of: "^[a-z0-9_-]+(\\.[a-z0-9_-]+)*$", options: .regularExpression) != nil ? id : nil
    }
}
