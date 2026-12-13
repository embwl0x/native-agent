import Foundation
import MacNerves
import NativeAgentCore
import SenseCore
// Blueprint: | `TurnDispatchClosure.swift` | `TurnDispatchClosure.withTurn`: dispatch coverage and the turn's held unfinished faces (made here for its own id) close after the turn's deferred work or abandonment, through Stop-safe settlement |

enum TurnDispatchClosure {
    nonisolated(nonsending) static func withTurn<T>(dataRoot: URL?, turn: Turn,
        afterReply: (T) -> AfterReply? = { _ in nil }, _ operation: (Turn) async throws -> T
    ) async rethrows -> T {
        var turn = TurnTraceBus.holdingDispatchCoverage(turn.openingMacForeground())
        let unfinished = turn.unfinishedFaces == nil ? AppToolExecutor.UnfinishedFaces(turn: turn.id) : nil
        if let unfinished { turn.unfinishedFaces = unfinished }
        let bus = TurnTraceContext.bus
        let close: @Sendable () async -> Void = { [turn] in
            await NativeAgentCore.settle {
                unfinished?.clear()
                await TurnTraceContext.$bus.withValue(bus) {
                    await TurnTraceContext.$turnId.withValue(turn.id) {
                        if dataRoot != nil { TurnTraceBus.fireFromContext(kind: "tool.dispatch.closed", turn: turn) }
                    }
                }
            }
        }
        do {
            let result = try await operation(turn)
            await MacFourVerbs.settleHeldFront(turn: turn)
            if let continuation = afterReply(result) { continuation.onSettled(close) }
            else { await close() }
            return result
        } catch {
            await MacFourVerbs.settleHeldFront(turn: turn)
            await close()
            throw error
        }
    }
}
