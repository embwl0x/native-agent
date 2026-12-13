import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+TurnRecord.swift` | `turn.record`: the record the turn faces' projection keeps of a turn (by default the calling turn, else the one named), read whole with the time it was read (its declared plan kept out of the conversation's saved receipt, wherever in an `app` call's answer, a batch's receipts included, a turn record stands), or refused when the app holds no record of that turn (or, in a turn an untrusted peer steers, when it is another conversation's) |

extension AppToolExecutor {
    static func transcribedTurnRecord(_ tool: String, result: JSONValue) -> JSONValue {
        switch tool.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "app", TurnRecord.action, TurnRecord.tool: withoutDeclaredPlan(result)
        default: result
        }
    }

    private static func withoutDeclaredPlan(_ value: JSONValue) -> JSONValue {
        switch value {
        case .object(var fields):
            if fields["turn"] != nil, fields["conversation"] != nil, fields["moved_at"] != nil, fields["steps"]?.arrayValue != nil {
                fields["plan"] = nil
            }
            return .object(fields.mapValues(withoutDeclaredPlan))
        case .array(let items): return .array(items.map(withoutDeclaredPlan))
        default: return value
        }
    }

    @MainActor
    func runTurnRecord(input: [String: JSONValue], turn: Turn) async -> JSONValue {
        let named = JSONValue.trimmedStringOrEmpty(input["turn"])
        let id = named.isEmpty ? turn.id : named
        guard let projection = NativeAgentEngine.forRoot(turn.dataRoot).turns.turnFaceProjection else {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_turn_record",
                detail: "The app's turn faces are not running, so it holds no turn's record yet.")
        }
        let own = ChatToolSessionInjection.currentSession(turn: turn)
        guard let record = await projection.record(turn: id), !turn.untrustedSteering || record.session == own else {
            return ChatToolOutcome.refusedBeforeRunning(code: "no_turn_record", detail: "The app holds no record of turn \(id): "
                + "it keeps the record of a turn a conversation shows, and of the newest \(TurnFaceProjection.recordsKept) turns.")
        }
        let now = Date()
        var result = record.json(at: now)
        if case .object(var fields) = result {
            fields["read_at"] = .string(LiveFaces.stamp(now))
            result = .object(fields)
        }
        return .object(["status": .string("ok"), "effects": .string("none"), "result": result, "detail": .string(record.words)])
    }
}
