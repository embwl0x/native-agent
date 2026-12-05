import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoorArgsContract.swift` | Typed decoding and schema for an action’s arguments |

struct DoorArgsContract: Sendable {
    let schema: JSONValue
    let bytes: Data

    let secretArgs: [String]
    let subject: [String]
    let names: [String: [String]]
    let references: [String: AppAction.ArgumentReference]

    init(schema: JSONValue, secretArgs: [String] = [], subject: [String] = [],
         names: [String: [String]] = [:], references: [String: AppAction.ArgumentReference] = [:]) {
        self.secretArgs = secretArgs
        self.subject = subject
        self.names = names
        self.references = references
        bytes = try! schema.serializedData(pretty: false)
        self.schema = try! JSONValue.parse(bytes)
    }

    init(fields: [DoorFieldDescriptor], constraints: [String: JSONValue],
         names: [String: [String]] = [:], references: [String: AppAction.ArgumentReference] = [:]) {
        self.init(fields: fields, constraints: constraints, required: fields.filter(\.required).map(\.name), names: names, references: references)
    }

    init(fields: [DoorFieldDescriptor], constraints: [String: JSONValue], required: [String]?,
         names: [String: [String]], references: [String: AppAction.ArgumentReference]) {
        var schema = constraints
        schema["type"] = .string("object")
        schema["properties"] = ToolSchema.obj(fields.map { ($0.name, $0.schema) })
        schema["required"] = required.map { .array($0.map(JSONValue.string)) }
        self.init(schema: .object(schema), secretArgs: fields.filter(\.secret).map(\.name),
                  subject: fields.filter(\.subject).map(\.name), names: names, references: references)
    }

    func admitHost(_ input: [String: JSONValue]) throws(ToolFailureError) {
        try DoorDecoder.admit(input, schema: schema, transportMetadata: true, declaredKeysOnly: true)
    }
}
