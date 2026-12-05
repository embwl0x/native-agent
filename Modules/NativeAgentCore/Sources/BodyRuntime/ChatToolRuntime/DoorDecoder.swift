import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoorDecoder.swift` | Decode and admit typed action arguments |

enum DoorDecoder {
    static func admit(_ input: [String: JSONValue], schema: JSONValue, path: String = "$",
                      transportMetadata: Bool = false, declaredKeysOnly: Bool = false) throws(ToolFailureError) {
        do throws(DoorAdmissionError) {
            try check(input, schema: schema, path: path, transportMetadata: transportMetadata, declaredKeysOnly: declaredKeysOnly)
        } catch { throw error.failure }
    }

    static func check(_ input: [String: JSONValue], schema: JSONValue, path: String,
                      transportMetadata: Bool = false, declaredKeysOnly: Bool = false) throws(DoorAdmissionError) {
        guard case .object(var fields) = schema else {
            throw .schemaUnavailable(ToolFailureError("The action's input schema must be an object.", effects: .none,
                owner: "Tool catalog", code: "tool_schema_unavailable",
                instruction: "Repair the registered input schema before calling it again.", recovery: .repair))
        }
        if declaredKeysOnly, fields["additionalProperties"] == nil {
            fields["additionalProperties"] = .bool(false)
        }
        let arguments = transportMetadata ? input.filter { !$0.key.hasPrefix("__") } : input
        if let problem = JSONValue.object(arguments).schemaProblem(schema: .object(fields), path: path) {
            guard problem.keyword == "schema" else { throw .badArguments(problem) }
            throw .schemaUnavailable(ToolFailureError("\(problem.words). Nothing ran.",
                argumentPath: problem.path, accepted: problem.expected, effects: .none,
                owner: "Tool catalog", code: "tool_schema_unavailable"))
        }
    }

    static func object<T: DoorObjectSchema>(_ type: T.Type, from value: JSONValue, path: String = "$") throws(DoorDecodeError) -> T {
        guard case .object(let fields) = value else { throw DoorDecodeError(path: path, accepted: "an object") }
        let schema = DoorArgsContract(fields: T.doorFields.all, constraints: T.constraints).schema
        var decoder = DoorObjectDecoder(fields, schema: schema, path: path)
        let object = try T(door: &decoder)
        try decoder.rejectUnknownKeys()
        return object
    }
}
