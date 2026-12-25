import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import DeskCore
import SenseCore
// Blueprint: | `ChatToolJSONRedaction.swift` | `ChatToolJSONRedaction`, `redactedResultJSON`: Redact before preview bounds. `redactedAnswer` hides every value under a credential's name; only where `find` and `ability.read` put an action's or ability's declared fields does the name stand with its description |

package enum ChatToolJSONRedaction {
    package nonisolated static func redactedAnswer(_ answer: JSONValue, tool: String, input: [String: JSONValue]) -> JSONValue {
        let redacted = TurnTraceRedactor.redactValue(answer)
        guard tool == "app", case .object(let said) = answer, case .object(var safe) = redacted else { return redacted }
        let action = JSONValue.trimmedScalarTextOrEmpty(input["action"]).lowercased()
        switch action.isEmpty && !JSONValue.trimmedScalarTextOrEmpty(input["find"]).isEmpty ? "find" : action {
        case "find":
            guard case .array(let actions)? = said["actions"], case .array(let hidden)? = safe["actions"] else { return redacted }
            safe["actions"] = .array(zip(actions, hidden).map { declaring($0, $1) })
        case "ability.read", "ability.read-version":
            guard let declares = said["declares"], let hidden = safe["declares"] else { return redacted }
            safe["declares"] = declaring(declares, hidden)
        default: return redacted
        }
        return .object(safe)
    }

    private nonisolated static func declaring(_ said: JSONValue, _ hidden: JSONValue) -> JSONValue {
        guard case .object(let said) = said, case .object(var safe) = hidden else { return hidden }
        for key in ["args_schema", "input_schema"] {
            if let schema = said[key] { safe[key] = TurnTraceRedactor.redactSchema(schema) }
        }
        if case .object(let params)? = said["params"] { safe["params"] = .object(params.mapValues(TurnTraceRedactor.redactSchema)) }
        return .object(safe)
    }

    package nonisolated static func injectionRedactedArgJSON(tool: String, json: String, turn: Turn?, catalog: [String: AppActionBinding]? = nil) -> String {
        if MacInjectionArgRedaction.normalized(tool) == "app" {
            guard let parsed = try? JSONValue.parse(Data(json.utf8)), case .object(let input) = parsed else {
                return "[redacted: \(tool) arguments could not be read]"
            }
            return (try? JSONValue.object(MacInjectionArgRedaction.redacted(tool: tool, input: input, turn: turn, catalog: catalog))
                .serialize(pretty: false)) ?? "[redacted: \(tool) arguments]"
        }
        guard MacInjectionArgRedaction.carriesSecretArgs(tool: tool, turn: turn, catalog: catalog) else { return json }
        guard let parsed = try? JSONValue.parse(Data(json.utf8)),
              case .object = parsed,
              let out = try? MacInjectionArgRedaction
                .redactedPayload(tool: tool, payload: parsed, turn: turn, catalog: catalog)
                .serialize(pretty: false) else {
            return "[redacted: \(tool) arguments]"
        }
        return out
    }

    package nonisolated static func redactedResultJSON(tool: String, json: String, turn: Turn?, catalog: [String: AppActionBinding]? = nil) -> String {
        let injection = MacInjectionToolNames.isInjectionTool(tool)
            || MacInjectionArgRedaction.carriesSecretArgs(tool: tool, turn: turn, catalog: catalog)
        let screen = MacScreenViewResultRedaction.carriesImage(tool: tool)
        guard injection || screen else { return json }
        guard let parsed = try? JSONValue.parse(Data(json.utf8)) else {
            return injection && (json.contains("\"") || json.contains("{"))
                ? "[redacted: \(tool) result]" : json
        }
        let redacted = MacInjectionResultRedaction.redacted(tool: tool,
            result: MacScreenViewResultRedaction.redacted(tool: tool, result: parsed), turn: turn, catalog: catalog)
        guard let out = try? redacted.serialize(pretty: false) else {
            return screen || json.contains("\"") || json.contains("{")
                ? "[redacted: \(tool) result]" : json
        }
        return out
    }

}
