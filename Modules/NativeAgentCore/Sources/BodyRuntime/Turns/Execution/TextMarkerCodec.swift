import MacNerves
import DeskCore
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TextMarkerCodec.swift` | `TextMarkerCodec` struct; `calls`, `throughLastMarker` |

struct TextMarkerCodec: Sendable {
    let turn: Turn?
    let schemas: [LLMToolSchema]
    let catalogNames: Set<String>
    let turnActiveTools: Set<String>

    init(schemas: [LLMToolSchema], turnActiveTools: Set<String>, catalogNames: Set<String>? = nil, turn: Turn?) {
        self.turn = turn
        self.schemas = schemas
        self.catalogNames = catalogNames ?? Set(schemas.map(\.name))
        self.turnActiveTools = turnActiveTools
    }


    private func offered(_ name: String) throws -> Bool {
        try catalogNames.contains(name) || turnActiveTools.contains(name) || schemas.contains { $0.name == name }
            || ToolCallCodec.resolvesActionMarker(name, schemas: schemas, turn: turn)
    }

    func calls(in text: String, recordShims: Bool = true) throws -> [ParsedToolCall] {
        try (ToolCallParser.writtenCalls(text, resolves: offered) ?? []).map { call in
            if let key = call.repeatedKeys.first {
                var refused = call
                refused.declarationFailure = ChatToolOutcome.failure(
                    error: ToolFailureError("The call gives \(key) more than once. Give each parameter once. Nothing ran.", effects: .none),
                    tool: call.name, effects: ToolFailureError.Effects.none)
                return refused
            }
            guard let descriptor = schemas.first(where: { $0.name == call.name }) else { return call }
            let schema = try descriptor.checkedParameters().objectValue!
            func restoreString(_ key: String, in fields: inout [String: JSONValue], schema: JSONValue?) {
                guard let raw = call.invokeRawText[key], let parsed = fields[key], let schema,
                      parsed.schemaProblem(schema: schema) != nil, JSONValue.string(raw).schemaProblem(schema: schema) == nil else { return }
                fields[key] = .string(raw)
                if recordShims {
                    TurnTraceBus.fireFromContext(kind: "shim.fired", payload: .object(["id": .string("L13"), "site":
                        .string("TextMarkerCodec.swift:calls")]), turn: turn)
                }
            }
            func flatCall(_ input: [String: JSONValue]) throws -> [String: JSONValue] {
                guard call.name == "app", let id = input["action"]?.stringValue,
                      input["args"] == nil || input["args"] == .null else { return input }
                var flat = ToolNameAliases.doorCall(call.name, input)
                guard var moved = flat["args"]?.objectValue else { return input }
                guard let action = try AppActions.action(id, in: AppActions.seedActions)
                    ?? turn.flatMap({ try AppActions.action(id, dataRoot: $0.dataRoot, turn: $0) }) else { return input }
                let schema = try action.arguments.projection(action).schema
                guard let properties = schema.objectValue?["properties"]?.objectValue else { return input }
                typealias Field = (key: String?, parsed: JSONValue, raw: JSONValue?)
                let supplied: [String: Field] = Dictionary(uniqueKeysWithValues: moved.map { key, value in
                    let raw = value.doubleValue == nil ? nil : call.invokeRawText[key].map(JSONValue.string)
                    return (key, (key, value, raw))
                })
                let binding = try AppActions.boundArguments(action, supplied, schema: schema, known: { field in
                    if let key = field.key, action.argumentReferences[key] != nil { return field.raw ?? field.parsed }
                    return field.parsed
                }, make: { (nil, $0, nil) }, accepts: { field, property in
                    field.parsed.schemaProblem(schema: property) == nil
                        || field.raw.map { $0.schemaProblem(schema: property) == nil } == true
                })
                guard binding.args.keys.allSatisfy({ properties[$0] != nil }) else { return input }
                let retained = Set(binding.args.values.compactMap { $0.key })
                let spelling = JSONValue.object(["type": .string("string")])
                for key in supplied.keys where !retained.contains(key) {
                    restoreString(key, in: &moved, schema: spelling)
                }
                for (name, field) in binding.args {
                    if let key = field.key, properties[key] != nil || field.raw != nil {
                        restoreString(key, in: &moved, schema: properties[name])
                    }
                }
                flat["args"] = .object(moved)
                return flat
            }
            let properties = schema["properties"]?.objectValue
            var input = call.input
            if let properties {
                do { input = try flatCall(input) }
                catch {
                    var refused = call
                    refused.declarationFailure = ChatToolOutcome.failure(error: error, tool: call.name, effects: ToolFailureError.Effects.none)
                    return refused
                }
                for key in call.invokeRawText.keys { restoreString(key, in: &input, schema: properties[key]) }
            }
            var parsed = ParsedToolCall(id: call.id, name: call.name, input: input)
            let composed = ["oneOf", "anyOf", "allOf"].contains { schema[$0] != nil }
            if let properties, !properties.isEmpty, !composed,
               schema["additionalProperties"] != .bool(true) {
                parsed.undeclaredKeys = input.keys.filter { properties[$0] == nil }.sorted()
            }
            return parsed
        }
    }

    func throughLastMarker(_ text: String) -> String {
        ToolCallParser.throughLastToolMarker(text)
    }

    static func appendResult(
        index: Int,
        id: String,
        toolName: String,
        isError: Bool,
        content: String,
        to carrier: inout String
    ) throws {
        let callID = ToolCallParser.escapingMarkers(inJSON: try JSONValue.string(id).serialize(pretty: false))
        let body = markerToolResultContent(content, isError: isError)
        carrier += """

        NativeAgent tool result #\(index + 1) for \(toolName) (call_id: \(callID)):
        \(body)
        """
    }


    func malformedCall(in text: String, resolvesTextCall: (String) throws -> Bool) throws -> ToolCallProtocolViolation? {
        if let calls = try ToolCallParser.writtenCalls(text, resolves: offered) { return calls.isEmpty ? ToolCallProtocolViolation.unreadCall : nil }
        return try ToolCallParser.formattedToolCallViolation(
            in: text, toolNames: catalogNames.union(turnActiveTools), parseInvoke: true,
            resolvesMarker: { try ToolCallCodec.resolvesActionMarker($0, schemas: schemas, turn: turn) },
            resolvesTextCall: resolvesTextCall)
    }


    static func systemLayout(
        _ context: TurnContext, catalog: CatalogSections
    ) throws -> (system: String, segments: SystemPromptSegments?) {
        guard let segments = context.systemSegments, let baseSystem = context.systemPrompt,
              segments.reassembles(into: baseSystem) else {
            throw ProviderRoutingError
                .configurationFailed("The text-marker request requires coherent system segments; its offered tool contract was not assembled.")
        }
        guard !context.toolSchemas.isEmpty || !context.toolsAvailable.isEmpty else { return (baseSystem, segments) }
        let floorBlock = renderFloor(rows: catalog.floor, appDoor: context.toolSchemas.contains { $0.name == "app" })
        let stable = segments.stable.isEmpty
            ? floorBlock
            : segments.stable + "\n\n" + floorBlock
        let reordered = SystemPromptSegments(
            stable: stable,
            dynamic: segments.dynamic
        )
        return (reordered.combined, reordered)
    }

    struct CatalogSections: Sendable {
        let floor: String
        let appended: String
    }

    static func catalogSections(
        schemas: [LLMToolSchema],
        names: [String]
    ) throws -> CatalogSections {
        let core = ToolDispatcher.alwaysOnCoreNames
        var floorRows: [String] = []
        var appendedRows: [String] = []
        var appendedTotal = 0
        if !schemas.isEmpty {
            let floorSchemas = schemas.filter { core.contains($0.name) }
                .sorted { $0.name < $1.name }
            let appendedSchemas = schemas.filter { !core.contains($0.name) }
            appendedTotal = appendedSchemas.count
            let row: (LLMToolSchema) throws -> String = { schema in
                let params = try parameterSummary(schema)
                let suffix = params.isEmpty ? "" : "(\(params))"
                return "- \(schema.name)\(suffix): \(compact(schema.description, limit: 180))"
            }
            floorRows = try floorSchemas.map { schema in
                let parameters = try schema.checkedParameters().serialize(pretty: false)
                return "- \(schema.name): \(schema.description)\n  JSON input schema: \(parameters)"
            }
            appendedRows = try appendedSchemas.prefix(80).map(row)
        } else {
            let floorNames = names.filter { core.contains($0) }.sorted()
            let appendedNames = names.filter { !core.contains($0) }
            appendedTotal = appendedNames.count
            floorRows = floorNames.map { "- \($0)" }
            appendedRows = appendedNames.prefix(80).map { "- \($0)" }
        }
        let omittedToolCount = max(0, appendedTotal - appendedRows.count)
        let disclosure = omittedToolCount > 0
            ? "\n- \(omittedToolCount) more you can call, not listed here."
            : ""
        return CatalogSections(
            floor: floorRows.joined(separator: "\n"),
            appended: ([appendedRows.isEmpty
                ? ""
                : "Also loaded this session (callable now with the same markers):\n" + appendedRows.joined(separator: "\n") + disclosure]
                + schemas.map(\.volatileCatalogAppendix)).filter { !$0.isEmpty }.joined(separator: "\n\n")
        )
    }

    private static func renderFloor(
        rows renderedRows: String,
        appDoor: Bool
    ) -> String {
        let example = appDoor
            ? #"<tool_use name="app">{"action":"<action id>","args":{"<arg>":"<value>"}}</tool_use>"#
            : #"<tool_use name="tool_name">{"arg":"value"}</tool_use>"#
        return """
        \(AnthropicOAuthTransport.textToolProtocolHeader)
        - Calls are written as text here, not through native tools.
        - If calling, put any progress words first, then ONE block outside code fences with a JSON object per call:
          <function_calls>
          \(example)
          </function_calls>
        - Stop at </function_calls>. Without calls, give the answer.
        - NativeAgent runs the calls and returns results. Never write results yourself. Describing a call does not run it.
        - Inside a JSON string, write </ as <\\/, which JSON reads as the same text.
        \(renderedRows.isEmpty ? "What you can call is listed with the current message." : "What you can call:\n" + renderedRows)
        """
    }

    private static func parameterSummary(_ schema: LLMToolSchema) throws -> String {
        let raw = try schema.checkedParameters().objectValue!
        guard let properties = raw["properties"]?.objectValue else { return "" }
        let required = Set(raw["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        let ordered = properties.keys.sorted { a, b in
            required.contains(a) != required.contains(b) ? required.contains(a) : a < b
        }
        return ordered.map { key in
            let requiredMarker = required.contains(key) ? "*" : ""
            guard let property = properties[key]?.objectValue,
                  let rawEnum = property["enum"]?.arrayValue,
                  (1...8).contains(rawEnum.count) else {
                return "\(key)\(requiredMarker)"
            }
            let values = rawEnum.compactMap(\.stringValue)
            guard values.count == rawEnum.count,
                  values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 40 }) else {
                return "\(key)\(requiredMarker)"
            }
            return "\(key)\(requiredMarker)=\(values.joined(separator: "|"))"
        }.joined(separator: ", ")
    }

    private static func compact(_ text: String, limit: Int) -> String {
        let oneLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard oneLine.count > limit else { return oneLine }
        let idx = oneLine.index(oneLine.startIndex, offsetBy: max(0, limit - 3))
        return String(oneLine[..<idx]) + "..."
    }
}
