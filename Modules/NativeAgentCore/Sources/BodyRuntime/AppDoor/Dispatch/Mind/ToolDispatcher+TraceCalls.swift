import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+TraceCalls.swift` | Landed calls by action, optional conversation and cutoff. Untrusted steering cannot read kept arguments |

extension ToolDispatcher {
    func traceCalls(turn: Turn, input: RecentTraceSummaryArgs, since: Date?, through: Date?, sessionID: String?) async throws -> JSONValue {
        func refuseUntrusted() throws {
            guard !turn.untrustedSteering else {
                throw AutonomyGateError.toolDenied(reason: "trace.calls reads the agent's own past calls, which can hold the user's words; a turn an untrusted agent steers gets none.")
            }
        }
        try refuseUntrusted()
        guard let named = input.action.trimmedNonEmpty else {
            throw ToolFailureError("""
                The calls view needs one action name to read its kept arguments. Nothing was read. \
                For dispatch events without an action name, use trace.recent with kind:"tool.dispatch" and omit view.
                """, argumentPath: "action", effects: .none, code: "action_required", recovery: .correctArguments)
        }
        guard let action = try AppActions.namedAction(named, dataRoot: dataRoot, turn: turn) else {
            let reason = "No action is called \(named); nothing was read. Find the one you mean with app {find:\"\(named)\"}."
            throw ToolFailureError(reason, argumentPath: "action", effects: .none, owner: "the action catalog", code: "unknown_action",
                instruction: "Find the action by what it should do; a removed action's replacement is found the same way.", recovery: .correctArguments)
        }
        let limit = max(1, min(input.limit?.wire.exactIntegerValue ?? 1, 20))
        try await (TurnTraceContext.bus ?? .shared).flush(turnId: turn.id)
        let calls = try await TurnTracePersistLane(dataRootOverride: dataRoot).keptCalls(
            of: action.id, limit: limit, since: since, through: through, sessionID: sessionID)
        try refuseUntrusted()
        var answer: [String: JSONValue] = ["status": .string("ok"), "action": .string(action.id), "calls": .array(calls)]
        if calls.isEmpty {
            answer["why"] = .string("No kept call of \(action.id) matches this read. Secret, redacted or over-16 KiB arguments are never kept.")
        }
        return .object(answer)
    }
}
