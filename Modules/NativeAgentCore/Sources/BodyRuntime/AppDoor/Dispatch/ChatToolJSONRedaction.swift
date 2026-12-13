import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import DeskCore
// Blueprint: | `ChatToolJSONRedaction.swift` | `ChatToolJSONRedaction`, `redactedResultJSON`: Redact before preview bounds. |

package enum ChatToolJSONRedaction {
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
