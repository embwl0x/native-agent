import Dispatch
import Foundation
import MindCore
import NativeAgentCore
import Synchronization
import PersistenceCore
import SenseCore
import ProviderRouting
import DeskCore
// Blueprint: | `TurnEngine+SessionHistory.swift` | Assemble checked transcript history, bounded replay and its trace evidence |


extension TurnEngine {
    public func buildTurnContextWithHistory(
        surface: String,
        userMessage: String,
        sessionId: String,
        historyLimit: Int,
        historyReader: SessionHistoryReader,
        personaOverride: String?,
        excludeHistoryRunId: String? = nil,
        imageBlocks: [LLMContentBlock] = [],
        queryUserMessage: String? = nil,
        startedNs: UInt64,
        turn: Turn, work: ChatTurnWork
    ) async throws -> (context: TurnContext, closedNs: UInt64)? {
        let rehearsing = work.rehearsingContext
        var trace = ContextStageTrace(turn: turn, partitioning: .historyBuild, startedNs: startedNs)
        trace.record(.historyEntry, since: startedNs, of: .historyBuild)
        let budgetStart = DispatchTime.now().uptimeNanoseconds
        let historyBudget: ContextBudgetPolicy.Resolved
        if rehearsing {
            if let window = turn.admission?.capabilities?.contextLength, window > 0 {
                historyBudget = try ContextBudgetPolicy.resolve(windowTokens: window)
            } else {
                historyBudget = ContextBudgetPolicy.floorBudget(floors: ContextBudgetPolicy.floors, windowTokens: nil)
            }
        } else {
            historyBudget = try ContextBudgetPolicy.resolve(turn: turn, dataRoot: historyReader.dataRoot)
        }
        trace.record(.historyBudget, since: budgetStart, of: .historyBuild)
        let queryMessage = queryUserMessage ?? userMessage
        let replacementAnswerID = turn.rows.replacementAssistantMessageID
        let currentTurnClock = clock()
        let quietHoursStart = DispatchTime.now().uptimeNanoseconds
        let quietHoursWindow = rehearsing ? nil : try readTurnQuietHours()
        let clockReading = Self.readTurnClock(now: currentTurnClock, quietHours: quietHoursWindow)
        trace.record(.historyQuietHours, since: quietHoursStart, of: .historyBuild)
        async let currentFacts = try currentTurnFacts(
            clock: clockReading,
            sessionID: sessionId,
            queryUserMessage: queryMessage, turn: turn, work: work
        )
        let build = HistoryContextBuild(trace: trace)
        let (prior, priorStats, replacementQuestion, current) = try await readPromptHistory(build, sessionId: sessionId, surface: surface,
            historyLimit: historyLimit, historyReader: historyReader,
            excludeHistoryRunId: excludeHistoryRunId, replacementAnswerID: replacementAnswerID, turn: turn, rehearsing: rehearsing)
        let currentUser = await SessionHistoryPromptRenderer.renderables(current.map { [$0] } ?? [],
            dataRoot: historyReader.dataRoot, cacheableOnly: rehearsing).first
        guard let (base, preparedHistory) = try await buildHistoryBase(build, prior: prior, dataRoot: historyReader.dataRoot, surface: surface,
            userMessage: userMessage, sessionId: sessionId, personaOverride: personaOverride, imageBlocks: imageBlocks,
            queryMessage: queryMessage, clockReading: clockReading,
            historyBudget: historyBudget, turn: turn, work: work) else {
            _ = try await currentFacts
            return nil
        }
        let contextWithHistory = historyThreadedContext(build, base: base, prior: prior, priorStats: priorStats,
            preparedHistory: preparedHistory, historyLimit: historyLimit, historyBudget: historyBudget,
            queryMessage: queryMessage, excludeHistoryRunId: excludeHistoryRunId,
            replacementQuestion: replacementQuestion, currentUser: currentUser)
        trace = build.trace
        let runtimeStartNs = DispatchTime.now().uptimeNanoseconds
        let facts = try await currentFacts
        let joinedNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.factsJoin, since: runtimeStartNs, until: joinedNs, of: .historyBuild)
        let clocked = try await contextByAppendingCurrentTurnFacts(
            contextWithHistory, facts: facts, sessionID: sessionId, clockNowOverride: currentTurnClock, trace: &trace, turn: turn, work: work)
        var finalContext = clocked
        let composedNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.factsCompose, since: joinedNs, until: composedNs, of: .historyBuild)
        trace.record(ContextStageName.contextClockRuntime, since: runtimeStartNs, until: composedNs)
        trace.setCount("userMessageChars", finalContext.userMessage.count)
        trace.setCount("toolSchemaCount", finalContext.toolSchemas.count)
        let closedNs = DispatchTime.now().uptimeNanoseconds
        finalContext.preparationMs = trace.emit(kind: "context.history.summary", surface: surface, closedAt: closedNs)
        return (finalContext, closedNs)
    }

    private func readPromptHistory(
        _ build: HistoryContextBuild, sessionId: String, surface: String, historyLimit: Int,
        historyReader: SessionHistoryReader, excludeHistoryRunId: String?,
        replacementAnswerID: String?, turn: Turn, rehearsing: Bool
    ) async throws -> (prior: [HistoryChatMessage], priorStats: SessionHistoryReadStats, replacementQuestion: String?,
                       current: HistoryChatMessage?) {
        var trace = build.trace
        let replacementQuestion = Mutex(turn.rows.replacementUserMessageID)
        @Sendable func beforeReplacedQuestion(_ messages: [HistoryChatMessage]) throws -> [HistoryChatMessage] {
            if let id = turn.resumingCheckpoint?.replacementUserMessageID {
                try SessionHistoryTail.requireQuestion(id, in: messages)
            }
            let id = replacementQuestion.withLock { questionID in
                if questionID == nil,
                   let answer = replacementAnswerID,
                   let end = messages.firstIndex(where: { $0.extras?.objectValue?["id"] == .string(answer) }),
                   let question = messages[..<end].last(where: { $0.role == "user" }),
                   let savedID = question.extras?.objectValue?["id"]?.stringValue {
                    questionID = savedID
                }
                return questionID
            }
            return SessionHistoryTail.select(messages, beforeQuestionID: id, excludingRunID: excludeHistoryRunId)
        }
        var prior: [HistoryChatMessage]
        let priorStats: SessionHistoryReadStats
        var current: HistoryChatMessage?
        if sessionId == Attention.stream {
            prior = []
            priorStats = SessionHistoryReadStats(mode: "mind_stream")
        } else if historyLimit > 0 {
            let selected: SessionHistoryReadResult
            let promptReadStart = DispatchTime.now().uptimeNanoseconds
            do {
                let readStart = DispatchTime.now().uptimeNanoseconds
                let read = try await historyReader.transcriptBytes(forSessionId: sessionId)
                let readNs = DispatchTime.now().uptimeNanoseconds &- readStart
                trace.record(.promptReadFile, nanoseconds: read.fileNanoseconds, of: .promptRead)
                trace.record(.promptReadReaderHop, nanoseconds: readNs &- read.fileNanoseconds, of: .promptRead)
                selected = historyReader.promptMessagesWithStats(transcript: read.bytes)
                let replay = selected.stats
                trace.record(.promptReadLines, nanoseconds: replay.splitNanoseconds, of: .promptRead)
                trace.record(.promptReadRowMemo, nanoseconds: replay.rowMemoNanoseconds, of: .promptRead)
                trace.record(.promptReadSelect, nanoseconds: replay.selectNanoseconds, of: .promptRead)
                trace.record(.promptReadMemoWrite, nanoseconds: replay.memoWriteNanoseconds, of: .promptRead)
                let messages = try selected.checkedMessages()
                prior = try beforeReplacedQuestion(messages)
                let question = replacementQuestion.withLock { $0 }
                if let run = excludeHistoryRunId ?? question {
                    current = messages.last { row in
                        row.extras?.objectValue.map { SentTurnContext.matches($0, runID: run, userMessageID: question) } ?? false
                    }
                }
                trace.record(.promptRead, since: promptReadStart, of: .historyBuild)
            } catch {
                trace.record(.promptRead, since: promptReadStart)
                if rehearsing || error is CancellationError { throw error }
                let path = historyReader.dataRoot.appendingPathComponent("chat/messages/\(sessionId).jsonl").path
                let nextCall = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(path)])])
                let failure = ToolFailureError(
                    "This conversation's history could not be read: \(error.localizedDescription) Repair its retained transcript before continuing.",
                    effects: .none, owner: path, nextCall: nextCall, code: "transcript_unavailable", recovery: .repair)
                RepairOwed.owe(historyReader.dataRoot, id: UUID().uuidString, kind: .run,
                    operation: "chat.history:\(sessionId)", owner: path, words: failure.localizedDescription, nextCall: nextCall)
                TurnTraceBus.fireFromContext(kind: "context.history.failed", sessionId: sessionId, surface: surface,
                    payload: .object(["code": .string("transcript_unavailable"), "reason": .string(error.localizedDescription)]), turn: turn)
                throw failure
            }
            if !rehearsing, selected.stats.mode != "missing" {
                RepairOwed.settle(historyReader.dataRoot, operation: "chat.history:\(sessionId)",
                    evidence: .init(source: "transcript", id: sessionId))
            }
            if let birth = turn.lineBirth, birth.line == sessionId {
                prior = try await bornKnowing(birth.from, historyReader: historyReader, surface: surface, turn: turn, rehearsing: rehearsing) + prior
            }
            priorStats = selected.stats
        } else {
            prior = []
            priorStats = SessionHistoryReadStats(mode: "history_disabled")
        }
        build.trace = trace
        return (prior, priorStats, replacementQuestion.withLock { $0 }, current)
    }

    private func bornKnowing(_ birth: AgentJob.Birth, historyReader: SessionHistoryReader, surface: String, turn: Turn,
                             rehearsing: Bool) async throws -> [HistoryChatMessage] {
        do {
            let read = try await historyReader.transcriptBytes(forSessionId: birth.session)
            return try historyReader.promptMessages(transcript: read.bytes, through: birth.boundary, withholding: birth.withheld)
        } catch {
            if rehearsing || error is CancellationError { throw error }
            let path = historyReader.dataRoot.appendingPathComponent("chat/messages/\(birth.session).jsonl").path
            let nextCall = ToolFailureError.call("app", ["action": .string("files.read"), "args": .object(["path": .string(path)])])
            let failure = ToolFailureError("""
                The conversation \(birth.session) this line was born knowing could not be read: \(error.localizedDescription) Repair that \
                conversation's retained transcript before continuing.
                """, effects: .none, owner: path, nextCall: nextCall, code: "transcript_unavailable", recovery: .repair)
            RepairOwed.owe(historyReader.dataRoot, id: UUID().uuidString, kind: .run,
                operation: "chat.history:\(birth.session)", owner: path, words: failure.localizedDescription, nextCall: nextCall)
            TurnTraceBus.fireFromContext(kind: "context.history.failed", sessionId: birth.session, surface: surface,
                payload: .object(["code": .string("transcript_unavailable"), "reason": .string(error.localizedDescription)]), turn: turn)
            throw failure
        }
    }

    private func buildHistoryBase(
        _ build: HistoryContextBuild, prior: [HistoryChatMessage], dataRoot: URL, surface: String, userMessage: String, sessionId: String,
        personaOverride: String?, imageBlocks: [LLMContentBlock], queryMessage: String,
        clockReading: TurnClockReading, historyBudget: ContextBudgetPolicy.Resolved, turn: Turn, work: ChatTurnWork
    ) async throws -> (base: TurnContext, preparedHistory: [SessionHistoryPromptRenderer.Renderable])? {
        var trace = build.trace
        let preparedHistory = await trace.measure(.prepare, of: .historyBuild) {
            await SessionHistoryPromptRenderer.renderables(prior, dataRoot: dataRoot, cacheableOnly: work.rehearsingContext)
        }
        try Task.checkCancellation()
        let exchangesStart = DispatchTime.now().uptimeNanoseconds
        let paired = ConversationHistory.pairExchanges(prior.map {
            (sessionId, $0.extras?.objectValue?["runId"]?.stringValue, $0.role,
             $0.role == "user" || $0.role == "assistant")
        })
        var exchangeWords: [Int: [String]] = [:]
        var exchangeOrder: [Int] = []
        func relevanceWords(_ row: HistoryChatMessage) -> String {
            if row.role == "assistant" { return ToolCallParser.stripProtocolDebris(row.content) }
            let origin = row.extras?.objectValue?["metadata"]?.objectValue?["origin"]?.objectValue
            guard row.role == "user", origin?["surface"] == .string("agent-bridge"), origin?["authored"] == .string("agent"),
                  row.content.hasPrefix(PeerTurnEffectPolicy.turnHeaderOpening) else { return row.content }
            return PeerTurnEffectPolicy.contactMessage(in: row.content) ?? row.content
        }
        for entry in paired {
            if exchangeWords[entry.exchange] == nil {
                exchangeOrder.append(entry.exchange)
                exchangeWords[entry.exchange] = []
            }
            if prior[entry.row].role == "user" {
                exchangeWords[entry.exchange, default: []].append(relevanceWords(prior[entry.row]))
            }
        }
        let recentTurns = prior.filter { $0.role == "user" || $0.role == "assistant" }.suffix(4).map(relevanceWords)
        let recentExchanges = exchangeOrder.map { exchangeWords[$0, default: []] }
        let offeredToolNames = ToolDispatcher.alwaysOnCoreNames
        var opening = turn
        opening[LifeDeliveredHere.self] = Self.lifeDelivered(in: prior, sessionID: sessionId)
        let baseStartNs = DispatchTime.now().uptimeNanoseconds
        trace.record(.historyExchanges, since: exchangesStart, until: baseStartNs, of: .historyBuild)
        let rawBase: TurnContext
        do {
            guard let built = try await buildTurnContext(
                surface: surface,
                userMessage: userMessage,
                personaOverride: personaOverride,
                imageBlocks: imageBlocks,
                recallQueryOverride: nil,
                includeClockContext: false,
                sessionID: sessionId,
                recentTurns: recentTurns,
                recentExchanges: recentExchanges,
                queryUserMessage: queryMessage,
                clockReading: clockReading,
                offeredToolNames: offeredToolNames,
                recallHistory: preparedHistory,
                budget: historyBudget,
                startedNs: baseStartNs,
             turn: opening, work: work) else { return nil }
            let returnedNs = DispatchTime.now().uptimeNanoseconds
            rawBase = built.context
            trace.record(.contextBase, since: baseStartNs, until: built.closedNs, of: .historyBuild)
            trace.record(.contextBaseReturn, since: built.closedNs, until: returnedNs, of: .historyBuild)
        } catch {
            trace.record(.contextBase, since: baseStartNs)
            throw error
        }
        let base = rawBase
        build.trace = trace
        return (base, preparedHistory)
    }

    private func historyThreadedContext(
        _ build: HistoryContextBuild, base: TurnContext, prior: [HistoryChatMessage], priorStats: SessionHistoryReadStats,
        preparedHistory: [SessionHistoryPromptRenderer.Renderable], historyLimit: Int,
        historyBudget: ContextBudgetPolicy.Resolved, queryMessage: String, excludeHistoryRunId: String?,
        replacementQuestion: String?, currentUser: SessionHistoryPromptRenderer.Renderable?
    ) -> TurnContext {
        var trace = build.trace
        var historyMessages: [LLMMessage] = []
        var historyMessageChars = 0
        var replayedRunIds = Set<String>()
        var heldRows = 0
        var historyRowCharacters: [String: Int] = [:]
        var historySnapshot: SessionHistoryTail?
        var contextWindow = "0:"
        let admissionStart = DispatchTime.now().uptimeNanoseconds
        if let admission = SessionHistoryMessages.admission(
            renderables: preparedHistory,
            historyLimit: historyLimit,
            budget: historyBudget
           ) {
            let projected = SessionHistoryMessages.project(admission)
            heldRows = admission.heldRows
            historyRowCharacters = projected.rowCharacters
            historySnapshot = SessionHistoryTail(admission, rowCharacters: projected.rowCharacters)
            contextWindow = projected.contextWindow
            replayedRunIds = projected.replayedRunIds
            historyMessages = projected.messages
            historyMessageChars = projected.messages.reduce(0) { total, message in
                total + message.content.reduce(0) {
                    if case .text(let text) = $1 { return $0 + text.count }
                    return $0
                }
            }
        }
        trace.record(.historyAdmission, since: admissionStart, of: .historyBuild)
        trace.setLabel("prefix.shapeVersion", "v2Prefix")
        trace.setCount("prefix.historyMessageCount", historyMessages.count)
        trace.setCount("prefix.historyMessageChars", historyMessageChars)
        trace.setCount("prefix.replayedTurnCount", replayedRunIds.count)
        trace.setCount("history.heldRows", heldRows)
        trace.setCount("history.reachedRows", preparedHistory.count - heldRows)
        trace.setCount("budget.windowTokens", historyBudget.windowTokens ?? 0)
        trace.setFlag("budget.derived", historyBudget.isDerived)
        trace.setCount("budget.memoryBlockChars", historyBudget.memoryBlockChars)
        trace.setCount("budget.recallRowLimit", historyBudget.recallRowLimit)
        let worldStart = DispatchTime.now().uptimeNanoseconds
        let historyBlock = SessionHistoryPromptRenderer.worldRecord(from: prior)
        trace.record(.historyWorld, since: worldStart, of: .historyBuild)
        trace.setCount("history.prompt.sourceBytes", priorStats.sourceBytes)
        trace.setCount("history.prompt.bytesRead", priorStats.bytesRead)
        trace.setCount("history.prompt.linesRead", priorStats.linesRead)
        trace.setCount("history.prompt.decoded", priorStats.decodedCount)
        trace.setCount("history.prompt.decodeCacheHits", priorStats.decodeCacheHits)
        trace.setCount("history.prompt.decodeCacheMisses", priorStats.decodeCacheMisses)
        trace.setCount("history.prompt.excludedByRunId", priorStats.excludedByRunId)
        trace.setCount("history.prompt.returned", priorStats.returnedCount)
        trace.setFlag("history.prompt.truncated", priorStats.truncated)
        trace.setCount("history.priorCount", prior.count)
        trace.setCount("historyBlockChars", historyBlock?.count ?? 0)
        var contextWithHistory = base
        if let historyBlock {
            contextWithHistory.turnReach.history = historyBlock
        }
        contextWithHistory.historyMessages = historyMessages
        contextWithHistory.historyRowCharacters = historyRowCharacters
        contextWithHistory.historyReplaySpec = SessionReplaySpec(historyLimit: historyLimit,
            excludedRunID: excludeHistoryRunId,
            replacementUserMessageID: replacementQuestion)
        contextWithHistory.historyReplaySpec?.historySnapshot = historySnapshot
        contextWithHistory.historyReplaySpec?.currentUser = currentUser
        contextWithHistory.historyReplaySpec?.historyReceipts = { heldIdentities in
            ChatTranscriptEvidenceRendering.recentReceiptStrip(from: prior, excluding: heldIdentities)
        }
        contextWithHistory.historyReplaySpec?.historyLeads = { heldIdentities in
            SessionHistoryPromptRenderer.renderDetailed(
                renderables: preparedHistory,
                deliveredHistoryIdentities: heldIdentities,
                userMessage: queryMessage,
                historyLimit: historyLimit,
                budget: historyBudget
            ).text
        }
        contextWithHistory.historyContextWindow = contextWindow
        build.trace = trace
        return contextWithHistory
    }

    final class HistoryContextBuild {
        var trace: ContextStageTrace
        init(trace: ContextStageTrace) { self.trace = trace }
    }

    nonisolated static func fireAssemblyStageEvent(surface: String, context: TurnContext, turn: Turn) {
        let segments = context.systemSegments
        let historyBlock = context.turnReach.history
        let historyMessageChars = context.historyMessages.reduce(0) { total, message in
            total + message.content.reduce(0) { if case .text(let text) = $1 { $0 + text.count } else { $0 } }
        }
        let systemTotal = context.systemPrompt?.count ?? 0
        let stableChars = segments?.stable.count ?? 0
        let dynamicChars = segments?.dynamic.count ?? 0
        let historyChars = historyBlock.count
        let dynamicNonHistoryChars = max(0, dynamicChars - historyChars
            - (historyChars > 0 && dynamicChars > historyChars ? 2 : 0))
        let payload: [String: JSONValue] = [
            "stableChars": .int(Int64(stableChars)),
            "dynamicChars": .int(Int64(dynamicChars)),
            "dynamicNonHistoryChars": .int(Int64(dynamicNonHistoryChars)),
            "historyChars": .int(Int64(historyChars)),
            "currentChars": .int(Int64(context.userMessage.count)),
            "systemTotalChars": .int(Int64(systemTotal)),
            "recalledCount": .int(Int64(context.recalled.count)),
            "segmented": .bool(segments != nil),
            "segmentCount": .int(Int64(segments != nil ? 2 : 1)),
            "shapeVersion": .string("v2Prefix"),
            "historyMessageCount": .int(Int64(context.historyMessages.count)),
            "historyMessageChars": .int(Int64(historyMessageChars)),
        ]
        TurnTraceBus.fireFromContext(
            kind: "assembly.stage",
            surface: surface,
            payload: .object(payload),
            turn: turn
        )
    }
}
