import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ThingArgument.swift` | A field that takes a kind: its id, or the thing itself reduced to its id and what the agent saw of it |

enum ThingArgument {
    static let mark = "thing"

    static func schema(_ kind: any DoorThing.Type, _ description: String? = nil) -> JSONValue {
        let seen = Dictionary(uniqueKeysWithValues: ([kind.identity] + kind.seen).map { ($0, JSONValue.object([:])) })
        let numbered = if case .fields(_, let fields)? = try? AnswerForm.of(kind) { fields.contains { $0.name == kind.identity && $0.form == .integer } } else { false }
        var fields: [String: JSONValue] = [mark: .string(kind.kind), "anyOf": .array([
            .object(["type": .string(numbered ? "integer" : "string")]),
            .object(["type": .string("object"), "required": .array([.string(kind.identity)]), "properties": .object(seen)]),
        ])]
        fields["description"] = description.map(JSONValue.string)
        fields["beside"] = kind.beside.isEmpty ? nil : .object(kind.beside.mapValues { .array($0.map(JSONValue.string)) })
        return .object(fields)
    }

    static func oneOrMany(_ kind: any DoorThing.Type, _ description: String? = nil) -> JSONValue {
        let one = schema(kind)
        var field = JSONValue.objectOrEmpty(one)
        field["description"] = description.map(JSONValue.string)
        let list = JSONValue.object(["type": .string("array"), "items": one, "minItems": .int(1)])
        field["anyOf"] = .array([list] + (field["anyOf"]?.arrayValue ?? []))
        return .object(field)
    }

    static func versioned(_ value: JSONValue, schema: JSONValue, in properties: [String: JSONValue],
                          arguments: [String: JSONValue], read: Bool) throws -> JSONValue {
        guard kind(schema) == "piece", let ref = (value.objectValue?["ref"] ?? value).stringValue,
              let made = PageAddress.versionedPiece(ref), made.version > 0,
              read || properties["version"] != nil || properties["of"] != nil else { return value }
        var piece = value.objectValue ?? [:]
        for version in [piece["version"], piece["of"], arguments["version"], arguments["of"]].compactMap({ $0 }) where version != .null {
            guard version.exactIntegerValue == made.version else {
                throw ToolFailureError("The Desk link names version \(made.version). Use that version or change the link.",
                    argumentPath: "args.ref", effects: .none, code: "conflicting_version", status: .refused, recovery: .correctArguments)
            }
        }
        piece["ref"] = .string(made.ref)
        piece["version"] = .int(Int64(made.version))
        return .object(piece)
    }

    static func beside(_ value: JSONValue, schema: JSONValue, in properties: [String: JSONValue]) -> [String: JSONValue] {
        guard let thing = value.objectValue, let beside = schema.objectValue?["beside"]?.objectValue else { return [:] }
        return beside.reduce(into: [:]) { found, entry in
            guard let said = thing[entry.key], said != .null,
                  let name = entry.value.arrayValue?.compactMap(\.stringValue).first(where: { properties[$0] != nil }) else { return }
            found[name] = said
        }
    }

    static func whole(_ given: [String: JSONValue], in properties: [String: JSONValue]) -> (name: String, thing: JSONValue)? {
        guard given.count > 1, let kinds = try? AppActions.kinds else { return nil }
        let fitting = properties.compactMap { name, schema -> String? in
            guard case .fields(_, let own)? = kind(schema).flatMap({ kinds[$0] }), let fields = schema.objectValue,
                  let identity = fields["anyOf"]?.arrayValue?.last?.objectValue?["required"]?.arrayValue?.first?.stringValue,
                  given[identity]?.scalarText != nil, name == identity || given[name] == nil else { return nil }
            let always = own.filter { !$0.optional }.map(\.name)
            guard always.allSatisfy({ given[$0] != nil }), always.count > 1 || given["action"] != nil else { return nil }
            let known = Set(own.map(\.name)).union(ActionAnswers.receipt), beside = fields["beside"]?.objectValue ?? [:]
            return given.keys.allSatisfy { $0 == identity || beside[$0] != nil || properties[$0] == nil && known.contains($0) } ? name : nil
        }
        return fitting.count == 1 ? (fitting[0], .object(given)) : nil
    }

    static func nullable(_ schema: JSONValue) -> JSONValue {
        guard case .object(var fields) = schema, let forms = fields["anyOf"]?.arrayValue else { return schema }
        fields["anyOf"] = .array([.object(["type": .string("null")])] + forms)
        return .object(fields)
    }

    static func kind(_ schema: JSONValue) -> String? {
        schema.objectValue?[mark]?.stringValue
    }

    static func reduced(_ value: JSONValue, schema: JSONValue) -> JSONValue {
        guard let fields = schema.objectValue else { return value }
        guard let kind = kind(schema) else {
            guard let items = fields["items"], Self.kind(items) != nil, case .array(let given) = value else { return value }
            return .array(given.map { reduced($0, schema: items) })
        }
        if case .array(let given) = value { return .array(given.map { reduced($0, schema: schema) }) }
        func addressed(_ value: JSONValue) -> JSONValue {
            guard case .string(let raw) = value else { return value }
            return .string(PageAddress.id(raw, kind: kind))
        }
        guard case .object(let thing) = value, let form = fields["anyOf"]?.arrayValue?.last?.objectValue,
              let identity = form["required"]?.arrayValue?.first?.stringValue, let given = thing[identity], given.scalarText != nil else { return addressed(value) }
        let id = addressed(given)
        let list = fields["anyOf"]?.arrayValue?.contains { $0.objectValue?["type"] == .string("array") } == true
        let seen = thing.filter { key, value in
            key != identity && value != .null && (form["properties"]?.objectValue?[key] != nil || list && fields["beside"]?.objectValue?[key] != nil)
        }
        return seen.isEmpty ? id : .object(seen.merging([identity: id]) { _, id in id })
    }

    static func joined(_ id: JSONValue, _ beside: [String: JSONValue], schema: JSONValue) -> [String: JSONValue]? {
        guard kind(schema) != nil, let form = schema.objectValue?["anyOf"]?.arrayValue?.last?.objectValue,
              let identity = form["required"]?.arrayValue?.first?.stringValue else { return nil }
        let seen = beside.filter { form["properties"]?.objectValue?[$0.key] != nil }
        return seen.isEmpty ? nil : seen.merging([identity: id]) { _, id in id }
    }

    static func id(_ value: JSONValue?) -> String? {
        switch value {
        case .string?, .int?: value?.scalarText
        case .object(let thing)?: thing["id"]?.scalarText
        default: nil
        }
    }

    static func saw(_ field: String, in value: JSONValue?) -> String? {
        value?.objectValue?[field]?.stringValue
    }
}

struct ThingGiven: Sendable, Equatable {
    let wire: JSONValue
    var id: String { ThingArgument.id(wire) ?? "" }
}

extension DoorFieldDescriptor {
    static func thing(_ name: String, _ kind: any DoorThing.Type, _ description: String? = nil, required: Bool = false, subject: Bool = false) -> Self {
        Self(name, ThingArgument.schema(kind, description), required: required, subject: subject)
    }

    static func things(_ name: String, _ kind: any DoorThing.Type, _ description: String? = nil, maxItems: Int? = nil, required: Bool = false) -> Self {
        var schema: [String: JSONValue] = ["type": .string("array"), "items": ThingArgument.schema(kind), "minItems": .int(1)]
        schema["description"] = description.map(JSONValue.string)
        schema["maxItems"] = maxItems.map { .int(Int64($0)) }
        return Self(name, .object(schema), required: required)
    }
}

extension DoorObjectDecoder {
    mutating func thingID(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> String? {
        guard let given = try value(field), given != .null else { return nil }
        guard case .string(let handle) = ThingArgument.reduced(given, schema: field.schema) else {
            throw DoorDecodeError(path: path + "." + field.name, accepted: "a \(ThingArgument.kind(field.schema) ?? "thing") or its id")
        }
        return handle
    }

    mutating func thing(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> ThingGiven? {
        guard let value = try value(field), value != .null else { return nil }
        let wire = ThingArgument.reduced(value, schema: field.schema)
        guard ThingArgument.id(wire)?.isEmpty == false else {
            throw DoorDecodeError(path: path + "." + field.name, accepted: "a \(ThingArgument.kind(field.schema) ?? "thing") or its id")
        }
        return ThingGiven(wire: wire)
    }

    mutating func things(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> [ThingGiven]? {
        guard let value = try value(field), value != .null else { return nil }
        guard case .array(let given) = ThingArgument.reduced(value, schema: field.schema), given.allSatisfy({ ThingArgument.id($0)?.isEmpty == false }) else {
            throw DoorDecodeError(path: path + "." + field.name, accepted: "a list of things or their ids")
        }
        return given.map(ThingGiven.init)
    }

    mutating func requiredThing(_ field: DoorFieldDescriptor) throws(DoorDecodeError) -> ThingGiven {
        guard let given = try thing(field) else {
            throw DoorDecodeError(path: path + "." + field.name, accepted: "a \(ThingArgument.kind(field.schema) ?? "thing") or its id")
        }
        return given
    }
}
