import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ToolDispatcher+TraceCalls.swift` | Landed calls by action, conversation, time, turn and receipt. Untrusted steering cannot read kept arguments |

extension ToolDispatcher {
    func traceCalls(turn: Turn, args: TraceCallsArgs) async throws -> JSONValue {
        func refuseUntrusted() throws {
            guard !turn.untrustedSteering else {
                throw AutonomyGateError.toolDenied(reason: "trace.calls reads the agent's own past calls, which can hold the user's words; a turn an untrusted agent steers gets none.")
            }
        }
        try refuseUntrusted()
        let filters = args.filters, reach = turn.reach, named = args.action
        guard let action = try AppActions.namedAction(named, dataRoot: dataRoot, turn: turn) else {
            let reason = "No action is called \(named); nothing was read. Find the one you mean with app {find:\"\(named)\"}."
            throw ToolFailureError(reason, argumentPath: "action", effects: .none, owner: "the action catalog", code: "unknown_action",
                instruction: "Find the action by what it should do; a removed action's replacement is found the same way.", recovery: .correctArguments)
        }
        let limit = reach.rows(filters.limit, usual: 1, most: 20)
        try await (TurnTraceContext.bus ?? .shared).flush(turnId: turn.id)
        let (calls, more) = try await TurnTracePersistLane(dataRootOverride: dataRoot).keptCalls(
            of: action.id, limit: limit, bytes: reach.bytes(512 * 1024), together: reach.isCode, since: try filters.start(),
            through: try filters.cutoff(Date()), sessionID: try filters.session(turn: turn, ownWhenOmitted: false),
            turnID: try filters.text("turn_id"), receiptIDs: filters.receiptIDs.map(Set.init))
        try refuseUntrusted()
        let next = more.map { more in
            var next = filters.wire
            next["action"] = .string(action.id)
            next["before"] = .string(String(more.timeIntervalSince1970.nextDown))
            return DoorCall("trace.calls", next)
        }
        return try TraceCalls(calls: calls, action: action.id, hasMore: more != nil, nextCall: next,
            why: calls.isEmpty ? "No kept call of \(action.id) matches this read. Secret, redacted or over-16 KiB arguments are never kept." : nil).answer(status: "ok")
    }
}
