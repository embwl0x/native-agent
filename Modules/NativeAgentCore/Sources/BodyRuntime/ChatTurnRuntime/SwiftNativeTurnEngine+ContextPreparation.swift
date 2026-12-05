import Dispatch
import Foundation
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
import ProviderRouting
// Blueprint: | `SwiftNativeTurnEngine+ContextPreparation.swift` | Order context gathering and close its final summary |

extension SwiftNativeTurnEngine {
    /// Current-turn image blocks stay on the in-flight user message, never in cached system segments.
    public func buildTurnContext(
        surface: String,
        userMessage: String,
        personaOverride: String?,
        imageBlocks: [LLMContentBlock] = [],
        recallQueryOverride: String? = nil,
        includeClockContext: Bool = true,
        sessionID: String? = nil,
        recentTurns: [String] = [],
        recentExchanges: [[String]] = [],
        // Relevance consumers use raw user text so wire tool hints cannot become recall vocabulary; nil uses the supplied message.
        queryUserMessage: String? = nil,
        // Freeze one turn-start instant so repeated builds cannot churn the dynamic clock line mid-turn.
        clockNowOverride: Date? = nil,
        offeredToolNames: Set<String>? = nil,
        turn: Turn, work: ChatTurnWork
    ) async throws -> TurnContext {
        let quietHoursWindow = try readTurnQuietHours()
        guard let built = try await buildTurnContext(
            surface: surface,
            userMessage: userMessage,
            personaOverride: personaOverride,
            imageBlocks: imageBlocks,
            recallQueryOverride: recallQueryOverride,
            includeClockContext: includeClockContext,
            sessionID: sessionID,
            recentTurns: recentTurns,
            recentExchanges: recentExchanges,
            queryUserMessage: queryUserMessage,
            clockNowOverride: clockNowOverride,
            quietHoursSnapshot: quietHoursWindow,
            offeredToolNames: offeredToolNames,
            budget: nil,
            startedNs: DispatchTime.now().uptimeNanoseconds,
            turn: turn, work: work) else {
            throw ToolFailureError("The turn's context did not finish preparing.", effects: .none)
        }
        return built.context
    }
    /// `budget` is the turn's budget when the caller already resolved it from the same data root; nil resolves it here.
    /// `startedNs` opens `context.base` at the caller's clock read; the result carries the instant its summary closed.
    func buildTurnContext(
        surface: String,
        userMessage: String,
        personaOverride: String?,
        imageBlocks: [LLMContentBlock],
        recallQueryOverride: String?,
        includeClockContext: Bool,
        sessionID: String?,
        recentTurns: [String],
        recentExchanges: [[String]],
        queryUserMessage: String?,
        clockNowOverride: Date?,
        quietHoursSnapshot: TurnQuietHoursWindow?,
        offeredToolNames: Set<String>? = nil,
        recallHistory: [SessionHistoryPromptRenderer.Renderable]? = nil,
        budget: ContextBudgetPolicy.Resolved?,
        startedNs: UInt64,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (context: TurnContext, closedNs: UInt64)? {
        let gathering = try openContextGathering(userMessage: userMessage, imageBlocks: imageBlocks,
            queryUserMessage: queryUserMessage, clockNowOverride: clockNowOverride, budget: budget, startedNs: startedNs,
            turn: turn, rehearsing: work.rehearsingContext)
        let queryMessage = gathering.queryMessage, currentTurnClock = gathering.currentTurnClock
        async let currentFacts = includeClockContext
            ? try currentTurnFacts(clockNow: currentTurnClock, quietHours: quietHoursSnapshot,
                               sessionID: sessionID, queryUserMessage: queryMessage, turn: turn, work: work)
            : nil
        var read = try await readAttentionAndRecallGate(gathering, surface: surface, recentTurns: recentTurns, turn: turn)
        let semantic = try await awaitQueryEmbedding(gathering, semanticQuery: read.semanticQuery, queryEmbeddingTicket: read.queryEmbeddingTicket,
            contextFlowMode: read.contextFlowMode, crossSessionRecall: read.crossSessionRecall)
        read.crossSessionRecall = try allowsCrossSessionRecall(turn) && read.crossSessionRecall
        gathering.trace.setFlag("memory.crossSessionRecall", read.crossSessionRecall)
        let core = try await readUserCore(gathering, surface: surface, crossSessionRecall: read.crossSessionRecall)
        let preparedContextTurn = try await prepareContextFlow(gathering, surface: surface, personaOverride: personaOverride,
            sessionID: sessionID, recentTurns: recentTurns, recentExchanges: recentExchanges, attention: read.attention,
            suppressActiveIntent: read.suppressActiveIntent, contextFlowMode: read.contextFlowMode, crossSessionRecall: read.crossSessionRecall,
            readyQueryEmbedding: semantic.readyQueryEmbedding, semanticRecallEnabled: semantic.semanticRecallEnabled,
            userMemoryCore: core.userMemoryCore, turn: turn)
        guard let route = gathering.route else {
            try Task.checkCancellation()
            _ = try? await intentionsContext(now: currentTurnClock, sessionID: sessionID, surface: surface, turn: turn, rehearsing: true)
            try Task.checkCancellation()
            _ = try? await episodicContext(sessionID: sessionID, crossSessionRecall: read.crossSessionRecall, now: currentTurnClock,
                turn: turn, rehearsing: true)
            return nil
        }
        let personaPick = try await compilePersona(gathering, surface: surface, personaOverride: personaOverride, sessionID: sessionID,
            preparedContextTurn: preparedContextTurn, userMemoryCore: core.userMemoryCore, turn: turn)
        let memories = try await recallMemories(gathering, surface: surface, recallQueryOverride: recallQueryOverride,
            recallHistory: recallHistory, preparedContextTurn: preparedContextTurn, crossSessionRecall: read.crossSessionRecall)
        let catalog = try await loadToolCatalog(gathering, surface: surface, offeredToolNames: offeredToolNames,
            preparedContextTurn: preparedContextTurn, turn: turn, work: work)
        let composed = try await composeTurnReach(gathering, intentionsStartNs: catalog.intentionsStartNs, surface: surface,
            sessionID: sessionID, crossSessionRecall: read.crossSessionRecall, preparedContextTurn: preparedContextTurn,
            userMemoryCore: core.userMemoryCore, userEstablished: core.userEstablished, compiledPersonaPrompt: personaPick.compiledPersonaPrompt,
            stableDocuments: personaPick.stableDocuments, stableUserCore: personaPick.stableUserCore, userDocument: personaPick.userDocument,
            remPins: memories.remPins, recalled: memories.recalled, turn: turn, work: work)
        let baseContext = baseTurnContext(gathering, route: route, surface: surface, userMessage: userMessage, imageBlocks: imageBlocks,
            quietHoursSnapshot: quietHoursSnapshot, preparedContextTurn: preparedContextTurn, resolvedPersonaID: personaPick.resolvedPersonaID,
            personaMap: personaPick.personaMap, personaFingerprint: personaPick.personaFingerprint, recalled: memories.recalled,
            toolNames: catalog.toolNames, toolSchemas: catalog.toolSchemas, reach: composed.reach, episodic: composed.episodic)
        var finalContext: TurnContext
        let factsJoinStart = DispatchTime.now().uptimeNanoseconds
        if let facts = try await currentFacts {
            let joinedNs = DispatchTime.now().uptimeNanoseconds
            gathering.trace.record(.factsJoin, since: factsJoinStart, until: joinedNs, of: .contextBase)
            // Prompt and summary share the same pinned active quiet-hour state.
            finalContext = try await contextByAppendingCurrentTurnFacts(
                baseContext, facts: facts, sessionID: sessionID, clockNowOverride: currentTurnClock, trace: &gathering.trace, turn: turn, work: work)
            let composedNs = DispatchTime.now().uptimeNanoseconds
            gathering.trace.record(.factsCompose, since: joinedNs, until: composedNs, of: .contextBase)
            gathering.trace.record(ContextStageName.contextClockRuntime, since: factsJoinStart, until: composedNs)
        } else {
            finalContext = baseContext
        }
        let closedNs = try closeContextSummary(gathering, finalContext: &finalContext, baseContext: baseContext, surface: surface,
            userMessage: userMessage, imageBlocks: imageBlocks, contextFlowMode: read.contextFlowMode, preparedContextTurn: preparedContextTurn,
            personaMap: personaPick.personaMap, remPins: memories.remPins, recalled: memories.recalled,
            servedContextMemoryIDs: memories.servedContextMemoryIDs, contextFlowMemoryAtomCount: memories.contextFlowMemoryAtomCount,
            toolNames: catalog.toolNames, toolSchemas: catalog.toolSchemas, deliveredRows: composed.deliveredRows)
        return (finalContext, closedNs)
    }
    final class ContextGathering {
        var trace: ContextStageTrace
        let turnBudget: ContextBudgetPolicy.Resolved
        let route: (admission: ModelAdmission, effort: String)?
        var rehearsing: Bool { route == nil }
        let queryMessage: String
        let currentTurnClock: Date
        let recallRepairRoot: URL
        // An unread recall input is a fact of this turn, never an empty successful
        // read and never a reason to replace the context owner or retry the read.
        var recallUnavailableReasons: [String] = []
        init(trace: ContextStageTrace, turnBudget: ContextBudgetPolicy.Resolved, route: (admission: ModelAdmission, effort: String)?, queryMessage: String, currentTurnClock: Date, recallRepairRoot: URL) {
            self.trace = trace
            self.turnBudget = turnBudget
            self.route = route
            self.queryMessage = queryMessage
            self.currentTurnClock = currentTurnClock
            self.recallRepairRoot = recallRepairRoot
        }
        func noteRecallUnavailable(_ error: Error, input: String, operation: String, owner: String, repairRequired: Bool = true) {
            let reason = error.localizedDescription.split(whereSeparator: \.isNewline).joined(separator: " ")
            recallUnavailableReasons.append("\(input): \(reason)")
            trace.setLabel(operation + ".unavailable", reason)
            if !rehearsing && repairRequired && (error as? NativeSemanticQueryError)?.repairRequired != false {
                RepairOwed.owe(recallRepairRoot, id: UUID().uuidString, kind: .run,
                    operation: operation, owner: owner, words: reason,
                    nextCall: "app {\"action\":\"doctor.run\"}")
            }
        }
    }
    private func openContextGathering(userMessage: String, imageBlocks: [LLMContentBlock], queryUserMessage: String?,
        clockNowOverride: Date?, budget: ContextBudgetPolicy.Resolved?, startedNs: UInt64, turn: Turn, rehearsing: Bool) throws -> ContextGathering {
        try Task.checkCancellation()
        var trace = ContextStageTrace(turn: turn, partitioning: .contextBase, startedNs: startedNs)
        if !rehearsing && userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && imageBlocks.isEmpty
        {
            throw TurnEngineError.emptyMessage
        }
        let turnBudget: ContextBudgetPolicy.Resolved
        if let budget { turnBudget = budget } else {
            let budgetStart = DispatchTime.now().uptimeNanoseconds
            turnBudget = try ContextBudgetPolicy.resolve(turn: turn, dataRoot: remPinsDataRoot)
            trace.record(.contextBudget, since: budgetStart, of: .contextBase)
        }
        let route: (admission: ModelAdmission, effort: String)?
        if rehearsing {
            route = nil
        } else {
            guard let admission = turn.admission,
                  let effort = admission.reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !effort.isEmpty else {
                throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
            }
            route = (admission, effort)
            trace.setFlag("provider.admissionReused", true)
        }
        // Explicit relevance text is authoritative even when blank, keeping wire hints out of recall.
        // Blank text skips query embedding; attention's topic terms do not stand in for it, since they do not enter selection.
        let queryMessage = queryUserMessage ?? userMessage
        trace.setCount("contextFlow.queryMessageChars", queryMessage.count)
        // Pin one instant for prompt and receipt; configured quiet hours alone do not prove the turn is inside them.
        let currentTurnClock = clockNowOverride ?? clock()
        return ContextGathering(trace: trace, turnBudget: turnBudget, route: route, queryMessage: queryMessage, currentTurnClock: currentTurnClock,
            recallRepairRoot: remPinsDataRoot ?? defaultDataRoot())
    }
    func allowsCrossSessionRecall(_ turn: Turn) throws -> Bool {
        let enabled = try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: remPinsDataRoot)
        return enabled && !turn.untrustedSteering
    }

    private func closeContextSummary(_ gathering: ContextGathering, finalContext: inout TurnContext, baseContext: TurnContext,
        surface: String, userMessage: String, imageBlocks: [LLMContentBlock], contextFlowMode: ContextFlowMode,
        preparedContextTurn: ContextPreparedTurn?, personaMap: [String: String], remPins: [REMPin], recalled: [MemoryRecallHit],
        servedContextMemoryIDs: [String], contextFlowMemoryAtomCount: Int?, toolNames: [String], toolSchemas: [LLMToolSchema],
        deliveredRows: [(hit: MemoryRecallHit, line: String)]) throws -> UInt64 {
        try Task.checkCancellation()
        if contextFlowMode == .active {
            gathering.trace.setFlag("contextFlow.active", preparedContextTurn != nil)
        }
        if let contextFlowMemoryAtomCount {
            gathering.trace.setMemoryRecallOutcome(.contextFlow(hitCount: contextFlowMemoryAtomCount))
        }
        gathering.trace.setCount("snapshot.toolNames", toolNames.count)
        gathering.trace.setCount("snapshot.toolSchemas", toolSchemas.count)
        gathering.trace.setCount("snapshot.toolSchemaParameterBytes", toolSchemas.reduce(0) { $0 + $1.parametersJSON.count })
        gathering.trace.setCount("persona.docCount", personaMap.count)
        gathering.trace.setCount("persona.docChars", personaMap.values.reduce(0) { $0 + $1.count })
        gathering.trace.setCount("remPins.count", remPins.count)
        // Injected identities unite recalled rows and packet provenance; the separate count covers rows only.
        gathering.trace.setInjectedMemoryIDs(baseContext.resolvedRecalledIds)
        gathering.trace.setCount("memory.recallHits.direct", recalled.count)
        gathering.trace.setCount("userMessageChars", userMessage.count)
        gathering.trace.setCount("imageBlockCount", imageBlocks.count)
        gathering.trace.setFlag("snapshot.requestScoped", true)
        let closedNs = DispatchTime.now().uptimeNanoseconds
        finalContext.preparationMs = gathering.trace.emit(kind: "context.summary", surface: surface, closedAt: closedNs)
        // Credit only accepted, rendered memories after pin deduplication; undelivered rows must not gain eviction-protecting use counts.
        finalContext.usageCreditMemoryIDs = servedContextMemoryIDs
            + deliveredRows.compactMap { row in
                guard case .object(let extras)? = row.hit.extras,
                      case .string(let id)? = extras["id"] else { return nil }
                return id
            }
        return closedNs
    }
}
