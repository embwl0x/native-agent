import Foundation
import MacNerves
import NativeAgentCore
import SenseCore
// Blueprint: | `TurnDispatchClosure.swift` | `TurnDispatchClosure.withTurn` settles dispatch coverage, observations, unfinished faces and the turn's Codex reader after deferred work or abandonment, even on Stop |

enum TurnDispatchClosure {
    nonisolated(nonsending) static func withTurn<T>(dataRoot: URL?, turn: Turn,
        afterReply: (T) -> AfterReply? = { _ in nil }, _ operation: (Turn) async throws -> T
    ) async rethrows -> T {
        var turn = TurnTraceBus.holdingDispatchCoverage(turn.openingMacForeground())
        let observations = turn[ScriptObservations.self]?.turnID == turn.id ? nil : ScriptObservations(turn.id)
        if let observations { turn[ScriptObservations.self] = observations }
        let operations = turn[DoorOperations.self]?.turnID == turn.id ? nil : DoorOperations(turn.id)
        if let operations { turn[DoorOperations.self] = operations }
        let reader = turn[CodexSessions.Reader.self]?.turnID == turn.id ? nil : CodexSessions.Reader(turn.id)
        if let reader { turn[CodexSessions.Reader.self] = reader }
        let unfinished = turn.unfinishedFaces == nil ? AppToolExecutor.UnfinishedFaces(turn: turn.id) : nil
        if let unfinished { turn.unfinishedFaces = unfinished }
        let bus = TurnTraceContext.bus
        let close: @Sendable () async -> Void = { [turn] in
            await NativeAgentCore.settle {
                observations?.close()
                operations?.close()
                unfinished?.clear()
                await reader?.close()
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
