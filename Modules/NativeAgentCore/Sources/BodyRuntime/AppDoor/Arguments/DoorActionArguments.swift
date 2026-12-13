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
        static let secret = Self("secret", ToolSchema.strSchema())
        static let receiptView = Self("receipts", ToolSchema.strSchema())
        static let openObject = Self("object*", DoorFieldDescriptor.openObject("", reason: "Caller-defined fields.", values: .any).schema)
        static let fromOwner = Self("object", nil)

        static func open(reason: String) -> Self {
            Self("object", DoorFieldDescriptor.openObject("", reason: reason, values: .implicit).schema)
        }
        static let numbers = Self("[number]", .object(["type": .string("array"), "items": .object(["type": .string("number")])]))
        static let strings = Self("[string]", .object(["type": .string("array"), "items": ToolSchema.strSchema()]))
        static let shortStrings = Self("[str]", strings.schema)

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
    let examples: [[String: JSONValue]]
    private let projected = Mutex<Result<Projection, any Error>?>(nil)

    init(_ fields: [Field], subject: [String], names: [String: [String]], references: [String: AppAction.ArgumentReference],
         declaredSecrets: [String], examples: [[String: JSONValue]]) {
        spellings = fields.map(\.spelling)
        self.fields = fields
        let secrets = Set(declaredSecrets)
        secretArgs = fields.flatMap { field in field.names.filter { field.secret || secrets.contains($0) } }
        self.subject = subject
        self.names = names
        self.references = references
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
