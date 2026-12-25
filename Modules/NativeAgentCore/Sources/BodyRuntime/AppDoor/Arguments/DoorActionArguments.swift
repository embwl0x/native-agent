import Foundation
import Synchronization
import PersistenceCore
// Blueprint: | `DoorActionArguments.swift` | Registered action argument shapes, declared example forms and their identity |

final class DoorActionArguments: Sendable {
    struct Shape: Sendable {
        let spelling: String
        let schema: JSONValue?
        fileprivate init(_ spelling: String, _ schema: JSONValue?) {
            self.spelling = spelling
            self.schema = schema
        }

        static let text = Self("", ToolSchema.strSchema())
        static let dateTime = Self("", DoorFieldDescriptor.string("", format: "date-time").schema)
        static let boolean = Self("bool", ToolSchema.boolSchema())
        static let integer = Self("int", ToolSchema.intSchema())
        static let number = Self("number", .object(["type": .string("number")]))
        static let list = Self("list", .object(["type": .string("array")]))
        static let array = Self("array", list.schema)
        static let any = Self("any", .object([:]))
        static func object(_ field: DoorFieldDescriptor) -> Self { Self("object", field.schema) }
        static let secret = Self("secret", ToolSchema.strSchema())
        static let openObject = Self("object*", DoorFieldDescriptor.openObject("", reason: "Caller-defined fields.", values: .any).schema)
        static let fromOwner = Self("object", nil)

        static func open(reason: String) -> Self {
            Self("object", DoorFieldDescriptor.openObject("", reason: reason, values: .implicit).schema)
        }
        static let numbers = Self("[number]", .object(["type": .string("array"), "items": .object(["type": .string("number")])]))
        static let strings = Self("[string]", .object(["type": .string("array"), "items": ToolSchema.strSchema()]))
        static let shortStrings = Self("[str]", strings.schema)

        static func thing(_ kind: any DoorThing.Type) -> Self { Self(kind.kind, ThingArgument.schema(kind)) }
        static func oneOrMany(_ kind: any DoorThing.Type) -> Self {
            Self(kind.kind + "|[" + kind.kind + "]", ThingArgument.oneOrMany(kind))
        }
        static func things(_ kind: any DoorThing.Type) -> Self {
            Self("[" + kind.kind + "]", .object(["type": .string("array"), "items": ThingArgument.schema(kind)]))
        }

        static func options(_ first: String, _ rest: String...) -> Self {
            options([first] + rest)
        }

        static func options(_ values: [String], nullable: Bool = false) -> Self {
            let schema = ToolSchema.enumStringSchema(values)
            return Self(values.joined(separator: "|"), nullable ? ToolSchema.nullable(schema) : schema)
        }

        static func objects<T: DoorObjectSchema>(_ type: T.Type, spelling: String) -> Self {
            Self(spelling, .object(["type": .string("array"), "items": DoorFieldDescriptor.object("", type).schema]))
        }
    }

    struct Field: Sendable {
        let spelling: String
        let names: [String]
        let optional: Bool
        let shape: Shape
        var secret: Bool { shape.spelling == "secret" }

        private init(_ name: String, _ shape: Shape, optional: Bool) {
            self.names = name.split(separator: "|").map(String.init)
            self.optional = optional
            self.shape = shape
            spelling = name + (optional ? "?" : "") + (shape.spelling.isEmpty ? "" : ":" + shape.spelling)
        }

        static func required(_ name: String, _ shape: Shape = .text) -> Self { Self(name, shape, optional: false) }
        static func optional(_ name: String, _ shape: Shape = .text) -> Self { Self(name, shape, optional: true) }

        func renaming(_ transform: (String) -> String) -> Self {
            Self(transform(names.joined(separator: "|")), shape, optional: optional)
        }

        init(admitted spelling: String) {
            self.spelling = spelling
            let parts = spelling.split(separator: ":", maxSplits: 1)
            let head = parts.first.map(String.init) ?? spelling
            names = head.trimmingCharacters(in: CharacterSet(charactersIn: "?")).split(separator: "|").map(String.init)
            optional = head.hasSuffix("?")
            let word = parts.dropFirst().first.map(String.init) ?? ""
            shape = Shape(word, ToolSignature.doorProperty(word))
        }
    }

    struct Way: Sendable {
        let name: String
        let keys: [String]
        let fixed: [String: JSONValue]
        let without: [String]
        let sample: [String: JSONValue]
        let inferred: [JSONValue]

        init(_ name: String, _ keys: [String] = [], fixed: [String: JSONValue] = [:], without: [String] = [], sample: [String: JSONValue] = [:], inferred: [JSONValue] = []) {
            self.name = name
            self.keys = keys + fixed.keys.sorted()
            self.fixed = fixed
            self.without = without
            self.sample = sample
            self.inferred = inferred
        }

        static func each(_ names: String...) -> [Self] { names.map { Self("", [$0]) } }

        static func declared(in schema: JSONValue) -> [Self] {
            let root = schema.objectValue
            let variants = (root?["anyOf"] ?? root?["oneOf"])?.arrayValue ?? []
            return variants.compactMap { choice in
                guard let fields = choice.objectValue, let required = fields["required"]?.arrayValue else { return nil }
                let properties = fields["properties"]?.objectValue ?? [:]
                let fixed = properties.compactMapValues { $0.objectValue?["const"] }
                let without = properties.keys.filter { properties[$0] == .bool(false) }.sorted()
                let keys = required.compactMap(\.stringValue).filter { fixed[$0] == nil }
                return Self(fields["title"]?.stringValue ?? "", keys, fixed: fixed, without: without,
                            sample: fields["examples"]?.arrayValue?.first?.objectValue ?? [:])
            }
        }

        var rule: JSONValue {
            var fields: [String: JSONValue] = ["required": .array(keys.map(JSONValue.string))]
            var properties = fixed.mapValues { JSONValue.object(["const": $0]) }
            for key in without { properties[key] = .bool(false) }
            if !properties.isEmpty { fields["properties"] = .object(properties) }
            if inferred.isEmpty { return .object(fields) }
            return .object(["anyOf": .array([.object(fields)] + inferred)])
        }

        var form: String {
            if keys.isEmpty { return "{}" }
            return keys.map { key in key + (fixed[key]?.scalarText.map { "=" + $0 } ?? "") }.joined(separator: "+")
        }

        func example(_ common: [String: JSONValue], properties: [String: JSONValue]) -> [String: JSONValue] {
            var result = common.merging(sample) { _, value in value }
            for key in keys {
                result[key] = fixed[key] ?? result[key] ?? ToolSignature.example(properties[key] ?? .object([:]), name: key)
            }
            return result
        }
    }

    static func choices(_ ways: [Way]) -> String {
        ways.map { $0.name.isEmpty ? $0.form : $0.form + " " + $0.name }.joined(separator: " | ")
    }

    var choices: String { Self.choices(ways) }

    func parameters(compact: Bool) -> String {
        guard !ways.isEmpty else { return spellings.joined(separator: ", ") }
        let selected = Set(ways.flatMap(\.keys))
        let other = fields.filter { selected.isDisjoint(with: $0.names) }
        let options = compact ? ways.map(\.form).joined(separator: "|") : choices
        let rest = other.map { field in
            compact ? field.names.joined(separator: "|") + (field.optional ? "" : "*") : field.spelling
        }
        return ([options] + rest).joined(separator: compact ? "," : ", ")
    }

    struct Projection: Sendable {
        let schema: JSONValue
        let form: Result<String, any Error>
        let example: JSONValue
        let examples: [JSONValue]
        let plural: [String]
    }

    let spellings: [String]
    let fields: [Field]
    let secretArgs: [String]
    let subject: [String]
    let names: [String: [String]]
    let references: [String: AppAction.ArgumentReference]
    let ways: [Way]
    let examples: [[String: JSONValue]]
    private let projected = Mutex<Result<Projection, any Error>?>(nil)

    init(_ fields: [Field], subject: [String], names: [String: [String]], references: [String: AppAction.ArgumentReference],
         declaredSecrets: [String], ways: [Way], examples: [[String: JSONValue]]) {
        spellings = fields.map(\.spelling)
        self.fields = fields
        let secrets = Set(declaredSecrets)
        secretArgs = fields.flatMap { field in field.names.filter { field.secret || secrets.contains($0) } }
        self.subject = subject
        self.names = names
        self.references = references
        self.ways = ways.isEmpty ? fields.filter { !$0.optional && $0.names.count > 1 }.flatMap { field in
            field.names.map { Way("", [$0]) }
        } : ways
        self.examples = examples
    }

    func projection(_ action: AppAction) throws -> Projection {
        try projected.withLock { result in
            if let result { return try result.get() }
            let built = Result { try AppActions.project(action) }
            result = built
            return try built.get()
        }
    }
}
