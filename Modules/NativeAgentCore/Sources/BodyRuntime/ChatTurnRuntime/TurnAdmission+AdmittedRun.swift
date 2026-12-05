import Foundation
import NativeAgentCore
import SenseCore
// Blueprint: | `TurnAdmission+AdmittedRun.swift` | Stop registration and session admission of an already accepted turn. |

extension TurnAdmission {
    /// Register the run for Stop before session admission waits; repeated acceptance of the same traced run is idempotent.
    static func admittedRun<T>(turn: Turn, arrival: TurnArrival, dataRoot: URL, waitForCapacity: Bool = false,
                               isolation: isolated (any Actor)? = #isolation,
                               operation: (Turn) async throws -> T) async throws -> Admitted<T> {
        let flag = turn.session.map { session in
            ChatCancelFlag.accept(dataRoot: dataRoot, sessionId: session, runId: turn.run, turnId: turn.id) }
        defer { flag.map(ChatCancelFlag.finish) }
        return try await TurnTraceContext.$turnId.withValue(turn.id) {
            try await TurnAdmission.shared.run(dataRoot: dataRoot, sessionID: turn.session, arrival: arrival, runID: turn.run,
                waitForCapacity: waitForCapacity, turn: turn) { admitted in
                try await operation(admitted)
            }
        }
    }
}
