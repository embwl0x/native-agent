import PersistenceCore
// Blueprint: | `DoorFieldDescriptor.swift` | Declared argument field and its schema |

struct DoorFieldDescriptor: Sendable {
    let name: String
    let schema: JSONValue
    let required: Bool
    let secret: Bool
    let subject: Bool

    init(_ name: String, _ schema: JSONValue, required: Bool, secret: Bool = false, subject: Bool = false) {
        self.name = name
        self.schema = schema
        self.required = required
        self.secret = secret
        self.subject = subject
    }

    static func string(_ name: String, _ description: String? = nil, required: Bool = false,
                       secret: Bool = false, subject: Bool = false, format: String? = nil) -> Self {
        Self(name, ToolSchema.strSchema(description, format: format), required: required, secret: secret, subject: subject)
    }

    func nullable() -> Self {
        Self(name, ToolSchema.nullable(schema), required: required, secret: secret, subject: subject)
    }

    static func int(_ name: String, _ description: String? = nil, minimum: Int? = nil, maximum: Int? = nil, required: Bool = false) -> Self {
        Self(name, ToolSchema.intSchema(description, minimum: minimum, maximum: maximum), required: required)
    }

    static func bool(_ name: String, _ description: String? = nil, required: Bool = false) -> Self {
        Self(name, ToolSchema.boolSchema(description), required: required)
    }

    static func number(_ name: String, _ description: String? = nil, minimum: Double? = nil, maximum: Double? = nil, required: Bool = false) -> Self {
        Self(name, ActionDescriptor.numSchema(description, minimum: minimum, maximum: maximum), required: required)
    }

    static func choice(_ name: String, _ values: [String], _ description: String? = nil, required: Bool = false) -> Self {
        Self(name, ToolSchema.enumStringSchema(values, description), required: required)
    }

    static func suggestedString(_ name: String, _ values: [String], _ description: String, required: Bool = false) -> Self {
        Self(name, .object(["description": .string(description), "anyOf": .array([ToolSchema.enumStringSchema(values), ToolSchema.strSchema()])]), required: required)
    }

    static func stringBoolOrNull(_ name: String, _ description: String, booleanFirst: Bool) -> Self {
        let forms = booleanFirst ? [ToolSchema.boolSchema(), ToolSchema.strSchema()] : [ToolSchema.strSchema(), ToolSchema.boolSchema()]
        return Self(name, .object(["description": .string(description), "anyOf": .array(forms + [.object(["type": .string("null")])])]), required: false)
    }

    static func strings(_ name: String, _ description: String? = nil, minItems: Int? = nil, maxItems: Int? = nil,
                        maxItemLength: Int? = nil, required: Bool = false) -> Self {
        Self(name, ActionDescriptor.stringArraySchema(description, minItems: minItems, maxItems: maxItems, maxItemLength: maxItemLength), required: required)
    }

    static func numbers(_ name: String, _ description: String, count: Int) -> Self {
        Self(name, .object(["type": .string("array"), "description": .string(description), "items": ActionDescriptor.numSchema(nil),
                            "minItems": .int(Int64(count)), "maxItems": .int(Int64(count))]), required: false)
    }

    static func object<T: DoorObjectSchema>(_ name: String, _ type: T.Type, description: String? = nil, declaresRequired: Bool = true, required: Bool = false) -> Self {
        var constraints = T.constraints
        if let description { constraints["description"] = .string(description) }
        let fields = T.doorFields.all
        let requiredNames = declaresRequired ? fields.filter(\.required).map(\.name) : nil
        let contract = DoorArgsContract(fields: fields, constraints: constraints, required: requiredNames, names: [:], references: [:])
        return Self(name, contract.schema, required: required)
    }

    static func objects<T: DoorObjectSchema>(_ name: String, _ type: T.Type, description: String? = nil, maxItems: Int? = nil, required: Bool = false) -> Self {
        var schema: [String: JSONValue] = ["type": .string("array"), "items": object(name, type).schema]
        schema["description"] = description.map(JSONValue.string)
        schema["maxItems"] = maxItems.map { .int(Int64($0)) }
        return Self(name, .object(schema), required: required)
    }

    static func emptyObject(_ name: String, description: String? = nil, declaresRequired: Bool = false) -> Self {
        var schema: [String: JSONValue] = ["type": .string("object"), "properties": .object([:]), "additionalProperties": .bool(false)]
        if declaresRequired { schema["required"] = .array([]) }
        schema["description"] = description.map(JSONValue.string)
        return Self(name, .object(schema), required: false)
    }

    enum OpenValues {
        case implicit, any, typed(JSONValue)
    }

    static func openObject(_ name: String, reason: String, description: String? = nil, values: OpenValues) -> Self {
        precondition(!reason.isEmpty)
        var schema: [String: JSONValue] = ["type": .string("object")]
        schema["description"] = description.map(JSONValue.string)
        switch values {
        case .implicit: break
        case .any: schema["additionalProperties"] = .bool(true)
        case .typed(let value): schema["additionalProperties"] = value
        }
        return Self(name, .object(schema), required: false)
    }
}
