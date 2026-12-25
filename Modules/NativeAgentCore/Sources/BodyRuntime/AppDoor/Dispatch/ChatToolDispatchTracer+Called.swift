import Foundation
import DeskCore
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `ChatToolDispatchTracer+Called.swift` | A landed call of one action kept whole as a value (`called`): its own arguments exactly, only when no redactor would alter them, its action takes and writes no secret, and they fit 16 KiB |

extension ChatToolDispatchTracer {
    static func called(turn: Turn, tool: String, input: [String: JSONValue], payload: [String: JSONValue], dataRoot: URL) -> JSONValue? {
        guard tool == "app", turn.doorPreview == nil, !isPreview(tool: tool, input: input), input["actions"] ?? .null == .null, input["script"] ?? .null == .null,
              let deed = TurnTracePersistLane.Deed(turn: turn.id,
                  fields: payload.filter { $0.key != "automaticOrigin" || $0.value != .string(WorkLooks.origin) }), deed.succeeded, !deed.wrapper,
              let id = payload["receipt"]?.objectValue?["action"]?.stringValue,
              let action = try? AppActions.action(id, dataRoot: dataRoot, turn: turn), action.id == id,
              action.secretArgs.isEmpty, !action.capabilities.contains(.credentialWrite) else { return nil }
        let call = ToolNameAliases.doorCall("app", input)
        let args: [String: JSONValue]
        switch call["args"] {
        case .object(let given)?: args = given
        case nil, .null?: args = [:]
        default: return nil
        }
        guard MacInjectionArgRedaction.redacted(tool: "app", input: input, turn: turn)["args"] ?? .object([:]) == .object(args),
              TurnTraceRedactor.redactValue(.object(args)) == .object(args),
              NativeAgentSecretRedactor.secretPath(.object(args)) == nil,
              ToolNameAliases.appCallPointers(.object(args)) == .object(args),
              let text = try? JSONValue.object(args).serialize(pretty: false),
              ChatSecretRedactor.redactText(text) == text, text.utf8.count <= TurnTraceEvent.calledBytes else { return nil }
        return .object(args)
    }
}
