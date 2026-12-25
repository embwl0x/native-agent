import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `TurnAdmission+AdmittedRun.swift` | Hold one Stop registration on the ingress Turn through producer settlement, a user's turn counted by `UserWaiting` for as long. |

extension TurnAdmission {
    static func registerStop(_ turn: Turn, sessionID: String) throws -> Turn {
        let held = try ChatCancelFlag.accept(turn, sessionId: sessionID)
        UserWaiting.shared.begin(held.run, serving: held.originPrincipal == "person" ? .user : .upkeep)
        return held
    }

    static func releaseStop(_ turn: Turn) {
        ChatCancelFlag.finish(turn)
        UserWaiting.shared.end(turn.run)
    }

    static func withStopRegistration<T>(turn: Turn, sessionID: String?, isolation: isolated (any Actor)? = #isolation,
                                        operation: (Turn) async throws -> T) async throws -> T {
        guard let sessionID else { return try await operation(turn) }
        let held = try registerStop(turn, sessionID: sessionID)
        defer { releaseStop(held) }
        return try await operation(held)
    }

    static func admittedAlone<T>(turn: Turn, dataRoot: URL, sessionID: String?, runID: String? = nil,
                                 isolation: isolated (any Actor)? = #isolation,
                                 operation: (Turn) async throws -> T) async throws -> T {
        try await withStopRegistration(turn: turn, sessionID: sessionID) { held in
            try await shared.runAlone(dataRoot: dataRoot, sessionID: sessionID, runID: runID, turn: held, operation: operation)
        }
    }

    static func admittedRun<T>(turn: Turn, arrival: TurnArrival, dataRoot: URL, waitForCapacity: Bool = false,
                               isolation: isolated (any Actor)? = #isolation,
                               operation: (Turn) async throws -> T) async throws -> Admitted<T> {
        return try await withStopRegistration(turn: turn, sessionID: turn.session) { held in
            try await TurnTraceContext.$turnId.withValue(held.id) {
                try await shared.run(dataRoot: dataRoot, sessionID: held.session, arrival: arrival, runID: held.run,
                    waitForCapacity: waitForCapacity, turn: held, operation: operation)
            }
        }
    }
}
