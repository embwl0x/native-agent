import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AppToolExecutor+TurnRecord.swift` | `turn.record`: the record the turn faces' projection keeps of a turn (by default the calling turn, else the one named), read whole with the time it was read, or refused when the app holds no record of that turn (or, in a turn an untrusted peer steers, when it is another conversation's) |

extension AppToolExecutor {
    @MainActor
    func runTurnRecord(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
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
        return try TurnReading(result: record.entry(at: now), detail: record.words).answer(status: "ok", ["effects": .string("none")])
    }
}
