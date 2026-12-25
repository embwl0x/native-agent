import NativeAgentCore
import Foundation
import NativeAgentShared
import SenseCore
import ProviderRouting
// Blueprint: | `TurnRunner+SessionMeasurement.swift` | `TurnRunner.withSessionContextMeasurement`: Bind request tail fitting to its turn |

extension TurnRunner {
    func withSessionContextMeasurement<T: Sendable>(sessionId: String, surface: String,
        turn: Turn, work: ChatTurnWork,
        _ body: (ChatTurnWork) async throws -> T) async throws -> T {
        let fit: SessionRequestFit.Handler = { [self] context, codec, round, window in
            try await self.fitRound(context, codec: codec, round: round, window: window, sessionId: sessionId,
                surface: surface, turn: turn)
        }
        return try await body(work.with(\.fit, fit))
    }
}
