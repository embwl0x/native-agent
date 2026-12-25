import Dispatch
import DeskCore
import Foundation
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
// Blueprint: | `TurnEngine+ContextRecall.swift` | Read query embeddings, user memory core and recalled memories |

extension TurnEngine {
    func awaitQueryEmbedding(_ gathering: ContextGathering, semanticQuery: String,
        queryEmbeddingTicket: ContextQueryEmbeddingTicket?, contextFlowMode: ContextFlowMode, crossSessionRecall: Bool) async throws
        -> (readyQueryEmbedding: ContextQueryEmbeddingValue?, semanticRecallEnabled: Bool) {
        let readyQueryEmbedding: ContextQueryEmbeddingValue?
        let embeddingWaitStartNs = DispatchTime.now().uptimeNanoseconds
        if contextFlowMode == .active, crossSessionRecall,
           !semanticQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                guard let queryEmbeddingTicket else {
                    throw NativeSemanticQueryError(detail: "No semantic reader admitted this turn. Repair the context embedding owner.")
                }
                readyQueryEmbedding = try await queryEmbeddingTicket.checkedValue()
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                readyQueryEmbedding = nil
                gathering.noteRecallUnavailable(error, input: "semantic recall", operation: "context.semantic_query")
            }
        } else {
            readyQueryEmbedding = nil
        }
        gathering.trace.setFlag("contextFlow.semanticQueryReady", readyQueryEmbedding != nil)
        gathering.trace.record(.queryEmbeddingWait, since: embeddingWaitStartNs, of: .contextBase)
        let semanticRecallEnabled = crossSessionRecall && (contextFlowMode != .active
            || semanticQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || readyQueryEmbedding != nil)
        return (readyQueryEmbedding, semanticRecallEnabled)
    }
    func readUserCore(surface: String, crossSessionRecall: Bool, turn: Turn) async throws
        -> (userMemoryCore: UserPicture?, notes: ContextStageNotes) {
        var notes = ContextStageNotes(turn: turn)
        var userMemoryCore: UserPicture?
        var userCoreUnavailable = false
        let userCoreStartNs = DispatchTime.now().uptimeNanoseconds
        if crossSessionRecall {
            if let dataRoot = remPinsDataRoot {
                do {
                    let core = try await MemoryStore.resolvedOwner(dataRoot: dataRoot).userPromptCoreTimed(surface: surface)
                    userMemoryCore = core.facts
                    notes.trace.setCount("memory.userCoreWorkMs", Int(core.workNanoseconds / 1_000_000))
                } catch {
                    if error is CancellationError { throw error }
                    try Task.checkCancellation()
                    notes.trace.setLabel("memory.userCoreErrorType", String(reflecting: type(of: error)))
                    userCoreUnavailable = true
                    notes.recallUnavailable(error, input: "user memory", operation: "memory.user_core")
                }
            } else {
                userCoreUnavailable = true
                notes.recallUnavailable(
                    ToolFailureError("The user memory data root is unavailable.", effects: .none,
                        owner: "memory/memory.sqlite", code: "memory_user_core_unavailable", recovery: .repair),
                    input: "user memory", operation: "memory.user_core")
            }
        }
        notes.trace.setFlag("memory.userCoreUnavailable", userCoreUnavailable)
        notes.trace.record(.userCore, since: userCoreStartNs)
        notes.trace.setCount("memory.userCoreFacts", userMemoryCore?.carried.count ?? 0)
        return (userMemoryCore, notes)
    }

    func recallMemories(_ gathering: ContextGathering, surface: String, sessionID: String?, recallQueryOverride: String?,
        recallHistory: [SessionHistoryPromptRenderer.Renderable]?, preparedContextTurn: ContextPreparedTurn?, crossSessionRecall: Bool)
        async throws -> (remPins: [REMPin], recalled: [MemoryRecallHit], servedContextMemoryIDs: [String], contextFlowMemoryAtomCount: Int?) {
        let queryMessage = gathering.queryMessage, turnBudget = gathering.turnBudget
        let remStartNs = DispatchTime.now().uptimeNanoseconds
        var remPins: [REMPin] = []
        if ReplyInfluence.voice.enabled(), let dataRoot = remPinsDataRoot {
            do {
                if let index = try await REMPinsReader.read(dataRoot: dataRoot) {
                    remPins = REMPinsReader.latest(index, latestN: 3)
                }
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                gathering.noteRecallUnavailable(error, input: "REM pins", operation: "rem_pins.read")
            }
        }
        gathering.trace.record(.remPinsRead, since: remStartNs, of: .contextBase)

        let memoryStartNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.setCount("budget.windowTokens", turnBudget.windowTokens ?? 0)
        gathering.trace.setFlag("budget.derived", turnBudget.isDerived)
        gathering.trace.setCount("budget.recallRowLimit", turnBudget.recallRowLimit)
        gathering.trace.setCount("budget.memoryBlockChars", turnBudget.memoryBlockChars)
        try Task.checkCancellation()
        gathering.trace.setFlag("history.recallQueryBuilt", false)
        gathering.trace.setCount("history.recallQueryChars", 0)
        var recalled: [MemoryRecallHit] = []
        var servedContextMemoryIDs: [String] = []
        var contextFlowMemoryAtomCount: Int?
        if let preparedContextTurn {
            contextFlowMemoryAtomCount = preparedContextTurn.packet.selectedItems.reduce(into: 0) {
                if $1.pointer.kind == .memory || $1.pointer.kind == .correction { $0 += 1 }
            }
            servedContextMemoryIDs = preparedContextTurn.selectedMemoryRecordIDs
        } else if let memory, crossSessionRecall {
            let expandedRecallQuery: String?
            if let query = recallQueryOverride ?? gathering.recallSubject {
                expandedRecallQuery = query
            } else if let recallHistory, let sessionID {
                expandedRecallQuery = await gathering.trace.measure(.recallQuery) {
                    SessionHistoryPromptRenderer.recallQuery(
                        userMessage: queryMessage, renderables: recallHistory, sessionID: sessionID
                    )
                }
                gathering.trace.setFlag("history.recallQueryBuilt", true)
                gathering.trace.setCount("history.recallQueryChars", expandedRecallQuery?.count ?? 0)
            } else {
                expandedRecallQuery = nil
            }
            let recallQuery = expandedRecallQuery?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveRecallQuery: String
            if let recallQuery, !recallQuery.isEmpty { effectiveRecallQuery = recallQuery }
            else { effectiveRecallQuery = queryMessage }
            do {
                recalled = try await memory.recall(
                    effectiveRecallQuery,
                    k: turnBudget.recallRowLimit,
                    persona: MemoryV2Defaults.personaID,
                    surface: surface,
                    associationsEnabled: gathering.associations
                )
                gathering.trace.setMemoryRecallOutcome(.succeeded(hitCount: recalled.count))
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                gathering.trace.setMemoryRecallOutcome(.failed(
                    errorType: String(reflecting: type(of: error))
                ))
                gathering.noteRecallUnavailable(error, input: "memory recall", operation: "memory.turn_recall")
            }
        } else {
            gathering.trace.setMemoryRecallOutcome(.notConfigured)
        }
        if preparedContextTurn == nil {
            gathering.trace.recordMicroseconds(.memoryRecall, since: memoryStartNs, of: .contextBase)
        } else if let selectionMicros = preparedContextTurn?.packet.receipt
            .measuredSelectionMicroseconds {
            gathering.trace.setMicroseconds(.memoryRecall, microseconds: Int64(selectionMicros))
        }
        if !remPins.isEmpty {
            recalled = recalled.filter { hit in
                !remPins.contains(where: { pin in
                    !hit.preview.isEmpty
                        && !pin.text.isEmpty
                        && (hit.preview.contains(pin.text) || pin.text.contains(hit.preview))
                })
            }
        }
        return (remPins, recalled, servedContextMemoryIDs, contextFlowMemoryAtomCount)
    }
}
