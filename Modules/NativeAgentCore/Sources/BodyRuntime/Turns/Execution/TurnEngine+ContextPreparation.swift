import Dispatch
import Foundation
import NativeAgentCore
import MindCore
import PersistenceCore
import SenseCore
import ProviderRouting
// Blueprint: | `TurnEngine+ContextPreparation.swift` | Start the reads that depend on nothing together (the conversation and the life around it, facts, core facts, intentions, catalogue, body, embedding, then what the ask brings to mind as soon as its reading stands), join them where they are chosen by, drop and read again what recall's permission changed under, share the clock and trace, and close the final summary |

extension TurnEngine {
    public func buildTurnContext(
        surface: String,
        userMessage: String,
        personaOverride: String?,
        imageBlocks: [LLMContentBlock] = [],
        recallQueryOverride: String? = nil,
        includeClockContext: Bool = true,
        sessionID: String? = nil,
        queryUserMessage: String? = nil,
        clockNowOverride: Date? = nil,
        offeredToolNames: Set<String>? = nil,
        turn: Turn, work: ChatTurnWork
    ) async throws -> TurnContext {
        let quietHoursWindow = try readTurnQuietHours()
        let clockReading = Self.readTurnClock(now: clockNowOverride ?? clock(), quietHours: quietHoursWindow)
        let built = try await buildTurnContext(
            surface: surface,
            userMessage: userMessage,
            personaOverride: personaOverride,
            imageBlocks: imageBlocks,
            recallQueryOverride: recallQueryOverride,
            includeClockContext: includeClockContext,
            sessionID: sessionID,
            history: nil,
            queryUserMessage: queryUserMessage,
            clockReading: clockReading,
            offeredToolNames: offeredToolNames,
            budget: nil,
            startedNs: DispatchTime.now().uptimeNanoseconds,
            turn: turn, work: work)
        return built.context
    }
    func buildTurnContext(
        surface: String,
        userMessage: String,
        personaOverride: String?,
        imageBlocks: [LLMContentBlock],
        recallQueryOverride: String?,
        includeClockContext: Bool,
        sessionID: String?,
        history: HistoryRequest?,
        queryUserMessage: String?,
        clockReading: TurnClockReading,
        offeredToolNames: Set<String>? = nil,
        budget: ContextBudgetPolicy.Resolved?,
        startedNs: UInt64,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (context: TurnContext, history: (prompt: LaidPrompt, trace: ContextStageTrace), closedNs: UInt64) {
        let gathering = try openContextGathering(userMessage: userMessage, imageBlocks: imageBlocks,
            queryUserMessage: queryUserMessage, currentTurnClock: clockReading.now, budget: budget, startedNs: startedNs,
            turn: turn)
        let queryMessage = gathering.queryMessage, currentTurnClock = gathering.currentTurnClock, pages = self.pages
        let recallWords = gathering.recallSubject ?? queryMessage
        async let opened = openHistory(history, turn: turn)
        let recallAtOpening = try admitRecall(gathering, turn: turn)
        async let currentFacts = includeClockContext
            ? try currentTurnFacts(clock: clockReading,
                               sessionID: sessionID, queryUserMessage: queryMessage, turn: turn, work: work)
            : nil
        async let held = privateChoice(in: turn.looksFresh ? nil : sessionID)
        async let userCore = readUserCore(surface: surface, crossSessionRecall: recallAtOpening, turn: turn)
        async let meant = readIntentions(at: currentTurnClock, sessionID: sessionID, surface: surface, turn: turn)
        async let offered = loadToolCatalog(surface: surface, offeredToolNames: offeredToolNames, turn: turn)
        async let body = readOpeningBody(sessionID: sessionID, turn: turn)
        async let pointing = ChatHistoryIndex.pointsBack(recallWords, dataRoot: turn.dataRoot)
        let read = try await readAttention(gathering, surface: surface, sessionID: sessionID)
        let historyJoinNs = DispatchTime.now().uptimeNanoseconds
        let conversation = try await opened
        let prompt = conversation.prompt
        gathering.trace.record(.historyJoin, since: historyJoinNs, of: .contextBase)
        let asked = await askMemories(gathering, after: prompt.recentTurns, crossSessionRecall: recallAtOpening, turn: turn)
        let semantic = try await awaitQueryEmbedding(gathering, semanticQuery: asked.query, queryEmbeddingTicket: asked.ticket,
            contextFlowMode: read.contextFlowMode, crossSessionRecall: recallAtOpening)
        let pointsBack = await pointing
        async let standing = Self.meet(queryMessage, reading: semantic.readyQueryEmbedding, pointsBack: pointsBack, surface: surface,
                                       session: sessionID, pages: pages, turn: turn)
        let openingJoinNs = DispatchTime.now().uptimeNanoseconds
        var core = try await userCore
        let intentions = try await meant
        let crossSessionRecall = try allowsCrossSessionRecall(turn) && recallAtOpening
        if crossSessionRecall != recallAtOpening {
            core = try await readUserCore(surface: surface, crossSessionRecall: crossSessionRecall, turn: turn)
        }
        gathering.trace.record(.openingJoin, since: openingJoinNs, of: .contextBase)
        gathering.trace.setFlag("memory.crossSessionRecall", crossSessionRecall)
        gathering.take(core.notes)
        gathering.take(intentions.notes)
        let preparedContextTurn = try await prepareContextFlow(gathering, surface: surface, personaOverride: personaOverride,
            sessionID: sessionID, recentTurns: prompt.recentTurns, pointsBack: pointsBack,
            attention: read.attention,
            suppressActiveIntent: read.suppressActiveIntent, contextFlowMode: read.contextFlowMode, crossSessionRecall: crossSessionRecall,
            readyQueryEmbedding: semantic.readyQueryEmbedding, semanticRecallEnabled: semantic.semanticRecallEnabled,
            userMemoryCore: core.userMemoryCore, focusedAtomIDs: intentions.context.focusedAtomIDs, turn: turn)
        let personaPick = try await compilePersona(gathering, surface: surface, personaOverride: personaOverride, sessionID: sessionID,
            preparedContextTurn: preparedContextTurn, userMemoryCore: core.userMemoryCore, turn: turn)
        let memories = try await recallMemories(gathering, surface: surface, sessionID: sessionID, recallQueryOverride: recallQueryOverride,
            recallHistory: history == nil ? nil : prompt.room.rendered, preparedContextTurn: preparedContextTurn, crossSessionRecall: crossSessionRecall)
        let catalogJoinNs = DispatchTime.now().uptimeNanoseconds
        let catalog = try await offered
        gathering.take(catalog.notes)
        let choiceJoinNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.openingJoin, since: catalogJoinNs, until: choiceJoinNs, of: .contextBase)
        let choice = try await held
        gathering.trace.record(.episodic, nanoseconds: choice.nanoseconds)
        let bodyJoinNs = DispatchTime.now().uptimeNanoseconds
        gathering.trace.record(.episodicJoin, since: choiceJoinNs, until: bodyJoinNs, of: .contextBase)
        let bodyRead = await body
        gathering.trace.record(.openingJoin, since: bodyJoinNs, of: .contextBase)
        if let bodyRead { gathering.trace.record(.body, nanoseconds: bodyRead.nanoseconds) }
        let standingJoinNs = DispatchTime.now().uptimeNanoseconds
        let stood = await standing, met = crossSessionRecall ? stood.met : nil
        let suggestions = crossSessionRecall == recallAtOpening ? stood.parts
            : await AppActions.comesToMind(queryMessage, met: nil, pages: pages, dataRoot: turn.dataRoot, turn: turn)
        let parts = suggestions(catalog.toolSchemas)
        gathering.trace.record(.openingJoin, since: standingJoinNs, of: .contextBase)
        let composed = try await composeTurnReach(gathering, intentions: intentions.context,
            preparedContextTurn: preparedContextTurn,
            userMemoryCore: core.userMemoryCore, personaPrompt: personaPick.personaPrompt,
            remPins: memories.remPins, recalled: memories.recalled, body: bodyRead?.value, parts: parts, turn: turn, work: work)
        gathering.trace.setFlag("clock.quietHoursActive", clockReading.activeQuietHours != nil)
        let baseContext = baseTurnContext(route: gathering.route, surface: surface, userMessage: userMessage, imageBlocks: imageBlocks,
            preparedContextTurn: preparedContextTurn, resolvedPersonaID: personaPick.resolvedPersonaID,
            personaMap: personaPick.personaMap, personaFingerprint: personaPick.personaFingerprint, recalled: memories.recalled,
            toolNames: catalog.toolNames, toolSchemas: catalog.toolSchemas, reach: composed.reach, privateChoice: choice.words,
            partsInMind: composed.partsInMind, activeDeskWork: composed.activeDeskWork)
        var finalContext: TurnContext
        let factsJoinStart = DispatchTime.now().uptimeNanoseconds
        if let facts = try await currentFacts {
            let joinedNs = DispatchTime.now().uptimeNanoseconds
            gathering.trace.record(.factsJoin, since: factsJoinStart, until: joinedNs, of: .contextBase)
            finalContext = try await contextByAppendingCurrentTurnFacts(
                baseContext, facts: facts, history: prompt.room.rows, sessionID: sessionID, trace: &gathering.trace, turn: turn, work: work)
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
        finalContext.met = met
        return (finalContext, conversation, closedNs)
    }
    @concurrent private nonisolated static func meet(_ ask: String, reading: ContextQueryEmbeddingValue?, pointsBack: Bool, surface: String,
        session: String?, pages: PartFaces?, turn: Turn) async -> (met: Met?, parts: AppActions.Suggestions) {
        let met = await Met.open(reading, pointsBack: pointsBack, surface: surface, session: session, turn: turn)
        return (met, await AppActions.comesToMind(ask, met: met, pages: pages, dataRoot: turn.dataRoot, turn: turn))
    }
    final class ContextGathering {
        let associations = NativeCognitionRuntime.replySettings().associations
        var trace: ContextStageTrace
        let turnBudget: ContextBudgetPolicy.Resolved
        let route: (admission: ModelAdmission, effort: String)
        let queryMessage: String
        let recallSubject: String?
        let currentTurnClock: Date
        var recallUnavailableReasons: [String] = []
        init(trace: ContextStageTrace, turnBudget: ContextBudgetPolicy.Resolved, route: (admission: ModelAdmission, effort: String),
             queryMessage: String, recallSubject: String?, currentTurnClock: Date) {
            self.trace = trace
            self.turnBudget = turnBudget
            self.route = route
            self.queryMessage = queryMessage
            self.recallSubject = recallSubject
            self.currentTurnClock = currentTurnClock
        }
        func noteRecallUnavailable(_ error: Error, input: String, operation: String) {
            var notes = ContextStageNotes(turn: nil)
            notes.recallUnavailable(error, input: input, operation: operation)
            take(notes)
        }
        func take(_ notes: ContextStageNotes) {
            trace.take(notes.trace)
            recallUnavailableReasons += notes.unavailable
        }
    }
    private func openContextGathering(userMessage: String, imageBlocks: [LLMContentBlock], queryUserMessage: String?,
        currentTurnClock: Date, budget: ContextBudgetPolicy.Resolved?, startedNs: UInt64, turn: Turn) throws -> ContextGathering {
        try Task.checkCancellation()
        var trace = ContextStageTrace(turn: turn, partitioning: .contextBase, startedNs: startedNs)
        if userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && imageBlocks.isEmpty
        {
            throw TurnEngineError.emptyMessage
        }
        let turnBudget: ContextBudgetPolicy.Resolved
        if let budget { turnBudget = budget } else {
            let budgetStart = DispatchTime.now().uptimeNanoseconds
            turnBudget = try ContextBudgetPolicy.resolve(turn: turn)
            trace.record(.contextBudget, since: budgetStart, of: .contextBase)
        }
        guard let admission = turn.admission,
              let effort = admission.reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines),
              !effort.isEmpty else {
            throw ProviderRoutingError.configurationFailed("The turn's admitted Think level is unavailable.")
        }
        trace.setFlag("provider.admissionReused", true)
        let queryMessage = queryUserMessage ?? userMessage
        trace.setCount("contextFlow.queryMessageChars", queryMessage.count)
        let subject = MindStream.boundThoughtID(turn) != nil && turn.userText == queryMessage
            ? turn[WorkConversation.Wake.self]?.subject : nil
        return ContextGathering(trace: trace, turnBudget: turnBudget, route: (admission, effort), queryMessage: queryMessage,
            recallSubject: subject, currentTurnClock: currentTurnClock)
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
        finalContext.memoryRecallOutcome = gathering.trace.memoryRecallOutcome
        gathering.trace.setCount("snapshot.toolNames", toolNames.count)
        gathering.trace.setCount("snapshot.toolSchemas", toolSchemas.count)
        gathering.trace.setCount("snapshot.toolSchemaParameterBytes", toolSchemas.reduce(0) { $0 + $1.parametersJSON.count })
        gathering.trace.setCount("persona.docCount", personaMap.count)
        gathering.trace.setCount("persona.docChars", personaMap.values.reduce(0) { $0 + $1.count })
        gathering.trace.setCount("remPins.count", remPins.count)
        gathering.trace.setInjectedMemoryIDs(baseContext.resolvedRecalledIds)
        gathering.trace.setCount("memory.recallHits.direct", recalled.count)
        gathering.trace.setCount("userMessageChars", userMessage.count)
        gathering.trace.setCount("imageBlockCount", imageBlocks.count)
        gathering.trace.setFlag("snapshot.requestScoped", true)
        let closedNs = DispatchTime.now().uptimeNanoseconds
        finalContext.preparationMs = gathering.trace.emit(kind: "context.summary", surface: surface, closedAt: closedNs)
        finalContext.usageCreditMemoryIDs = servedContextMemoryIDs
            + deliveredRows.compactMap { row in
                guard case .object(let extras)? = row.hit.extras,
                      case .string(let id)? = extras["id"] else { return nil }
                return id
            }
        return closedNs
    }
}
