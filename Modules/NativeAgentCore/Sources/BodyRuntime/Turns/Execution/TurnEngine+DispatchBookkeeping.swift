import Dispatch
import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
// Blueprint: | `TurnEngine+DispatchBookkeeping.swift` | Join dispatch bookkeeping on success, failure and Stop, skipping the user-row search for a confirmed hidden input at the same revision |


extension TurnEngine {
    nonisolated static func preparePrefixTelemetry(_ seed: ConversationPrefixSeeding.Seed) async
        -> (snapshot: ConversationPrefixTelemetrySnapshot, milliseconds: Int64) {
        let start = DispatchTime.now().uptimeNanoseconds
        let snapshot = ConversationPrefixSeeding.telemetry(seed,
            toolSchemaFingerprint: toolSchemaFingerprint(seed.context.toolSchemas))
        return (snapshot, Int64((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
    }

    nonisolated static func recordDispatchBookkeeping(
        seed: ConversationPrefixSeeding.Seed,
        surface: String, sessionId: String?, runId: String?,
        userMessageID: String?, dataRoot: URL?, turn: Turn
    ) async -> ConversationPrefixTelemetrySnapshot {
        async let telemetry = preparePrefixTelemetry(seed)
        var trace = ContextStageTrace(turn: turn)
        let persistStart = DispatchTime.now().uptimeNanoseconds
        if let sessionId, !sessionId.isEmpty, let runId, !runId.isEmpty {
            if userMessageID == nil, seed.context.historyReplaySpec?.currentUser == nil,
               let missing = turn[TurnRunner.HiddenInputWithoutRow.self],
               missing.stillMissing(sessionID: sessionId, runID: runId, dataRoot: dataRoot) {
                trace.setFlag("transcript.skippedHiddenSave", true)
            } else if let saved = await settle({
                await seed.sentContext.persist(sessionID: sessionId, runID: runId,
                    userMessageID: userMessageID, replaying: seed.context.historyReplaySpec?.currentUser, dataRoot: dataRoot)
            }) {
                if let lines = saved.lines { trace.setCount("transcript.carriedLines", lines) }
                trace.setFlag("transcript.updatedDecodedRow", saved.keptRows)
            }
        }
        trace.record(.sentContextPersist, since: persistStart)
        let prefix = await telemetry
        trace.setTiming(.prefixTelemetry, milliseconds: prefix.milliseconds)
        trace.setFlag("parallelWithDispatch", true)
        trace.emit(kind: "turn.bookkeeping.summary", surface: surface)
        return prefix.snapshot
    }

    nonisolated static func recordWireSnapshot(
        request: ConversationPrefixSeeding.Request, messages: [LLMMessage],
        publication: ContextFedRecord.Publication?, prefix: ConversationPrefixTelemetrySnapshot?,
        surface: String, sessionId: String?, runId: String?, turn: Turn
    ) async {
        var trace = ContextStageTrace(turn: turn)
        let start = DispatchTime.now().uptimeNanoseconds
        fireContextSnapshotEvent(surface: surface, request: request, messages: messages,
            publication: publication, prefix: prefix, turn: turn, sessionId: sessionId, runId: runId, emitReady: false)
        fireAssemblyStageEvent(surface: surface, context: request.seed.context, turn: turn)
        trace.record(.contextSnapshot, since: start)
        trace.setFlag("parallelWithDispatch", true)
        trace.emit(kind: "turn.bookkeeping.summary", surface: surface)
    }
}
